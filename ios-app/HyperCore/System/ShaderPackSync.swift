import Foundation

/// Shader packs shared through the user's NAS (Réglages › Sources › « Synchroniser les packs de shaders sur le NAS », off by default): a pack built on one device is
/// fetched by another one (or after a reinstall) before its stage 3, instead of translating every shader again.
///
/// * **Pull** (`pullBeforeBuild`, before the chain starts): the NAS folder of this device's key is listed, the sidecar read and judged (`ShaderPackSyncLogic.pullDecision`),
///   then the pack is fetched to `tmp/`, its size and SHA-256 checked, and moved to `Documents/<TitleID>.shaders.tar`, where stage 3's `install_shader_packs` validates and
///   unpacks it (the HTTPS mirror's path).  Best effort: the listing and the sidecar have a short time limit, the pack stops when it stalls, and any failure only means the
///   build translates as it would have.
/// * **Push** (`pushAfterBuild`, after a build that ended well): when the local pack is whole and newer than the NAS's, it is exported (`ibuilder_shader_pack_export`) and
///   sent with `UploadStore` (in the background, with its row under « Envois en cours »), then its sidecar.
///
/// The NAS layout and every decision are in `ShaderPackSyncLogic` (tested by scripts/gate-swift-tests.sh).
enum ShaderPackSync {
    /// The listing and the sidecar: answered within this, or the pull is skipped.
    static let quickTimeout: Double = 20
    /// The pack's transfer stops when no byte came for this long.
    static let stallTimeout: Double = 45

    // MARK: Where

    /// The NAS chosen for the sync, while it is usable (its key pinned, its secret stored).  Never in an exported game's player (as `AutoSaveSync`).
    @MainActor static func source() -> GameSource? {
        let id = AppSettings.string(ShaderPackSyncLogic.settingKey) ?? ""
        guard !id.isEmpty, !ExportedGame.isPlayer else { return nil }
        return UploadStore.shared.targets.first { $0.id == id && $0.kind == .sftp }
    }

    /// This device's key for a game: nil when the library has no AIR compiler fingerprint (no stage 3) or a name is not safe.
    static func key(titleID: String, chain: String, flags: UInt32) -> ShaderPackSyncLogic.Key? {
        let tid = titleID.uppercased()
        guard ShaderPackNames.isTitleID(tid) else { return nil }
        let docs = Engine.documents.path
        let text = Engine.text { buf, cap in docs.withCString { d in tid.withCString { t in ibuilder_shader_pack_sync_key(d, t, buf, cap) } } }
        guard let k = ShaderPackSyncLogic.parseSyncKey(text) else { return nil }
        return ShaderPackSyncLogic.key(titleID: tid, chain: chain, profile: Engine.cacheDir(word: flags), compilerFP: k.compilerFP, airEmit: k.airEmit)
    }

    /// `Documents/shaders/<cache profile>/<TitleID>`: the only pack the sync reads or sends (never the profile-less one).
    static func packDir(_ key: ShaderPackSyncLogic.Key) -> URL {
        Engine.documents.appendingPathComponent("shaders", isDirectory: true)
            .appendingPathComponent(key.profile, isDirectory: true)
            .appendingPathComponent(key.titleID, isDirectory: true)
    }

    /// The installed pack of the key, as `ShaderPackSyncLogic` reads it (nil: none, or no `pack.txt`).
    static func localSummary(_ key: ShaderPackSyncLogic.Key) -> ShaderPackSyncLogic.PackSummary? {
        let dir = packDir(key)
        let fm = FileManager.default
        guard let txt = try? String(contentsOf: dir.appendingPathComponent("pack.txt"), encoding: .utf8),
              fm.fileExists(atPath: dir.appendingPathComponent("shader_map.tsv").path),
              let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
        var entries: [(name: String, size: Int64)] = []
        for name in names where !name.hasPrefix(".") {
            let url = dir.appendingPathComponent(name)
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            if vals?.isSymbolicLink == true { continue }
            if vals?.isDirectory == true {
                entries.append((name, folderBytes(url)))
            } else if vals?.isRegularFile == true {
                entries.append((name, Int64(vals?.fileSize ?? 0)))
            }
        }
        return ShaderPackSyncLogic.summary(packTxt: txt, entries: entries)
    }

    private static func folderBytes(_ dir: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: []) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }

    private static func freeBytes() -> Int64? {
        (try? Engine.documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    /// `ibuilder_shader_pack_state`: `ready` when the key's library and map are there (and no tar waits).
    private static func isReady(_ key: ShaderPackSyncLogic.Key) -> Bool {
        let docs = Engine.documents.path
        let word = Engine.text { buf, cap in
            docs.withCString { d in key.titleID.withCString { t in key.profile.withCString { p in key.chain.withCString { c in
                ibuilder_shader_pack_state(d, t, p, c, buf, cap)
            } } } }
        }
        return word == "ready"
    }

    // MARK: The NAS side

    private struct Remote {
        let source: GameSource
        let cfg: SFTPConfig
        let secret: String
        let passphrase: String?
        /// the key's folder, as a path for the core
        let dir: String
    }

    private static func remote(_ src: GameSource, key: ShaderPackSyncLogic.Key) -> Remote? {
        guard let cfg = src.sftp, cfg.isComplete, !cfg.hostKey.isEmpty,
              let secret = SFTPSecrets.get(source: src.id, field: "secret"),
              let dir = ShaderPackSyncLogic.remotePath(base: cfg.folder, parts: ShaderPackSyncLogic.remoteDirComponents(key)) else { return nil }
        return Remote(source: src, cfg: cfg, secret: secret, passphrase: SFTPSecrets.get(source: src.id, field: "passphrase"), dir: dir)
    }

    private enum Listed {
        case files(meta: SFTP.Entry?, pack: SFTP.Entry?)
        /// the key's folder does not exist yet: nothing was ever sent for it
        case empty
        case failed(String)
        case timedOut
    }

    private static func list(_ r: Remote, key: ShaderPackSyncLogic.Key) async -> Listed {
        var cfg = r.cfg
        cfg.folder = r.dir
        let (secret, passphrase) = (r.secret, r.passphrase)
        guard let result = await bounded(quickTimeout, { SFTP.list(cfg, secret: secret, passphrase: passphrase) }) else { return .timedOut }
        switch result {
        case .success(let l):
            return .files(meta: l.files.first { $0.rel == ShaderPackSyncLogic.metaFileName(key) },
                          pack: l.files.first { $0.rel == ShaderPackSyncLogic.packFileName(key) })
        case .failure(let e):
            let text = e.text
            if text.lowercased().contains("no such file") { return .empty }
            // the servers word a missing folder their own way: when the source's own folder lists, the connection is fine and the key's folder is what is missing
            let base = r.cfg
            guard let probe = await bounded(quickTimeout, { SFTP.listDirs(base, secret: secret, passphrase: passphrase) }) else { return .timedOut }
            if case .success = probe { return .empty }
            return .failed(text)
        }
    }

    /// Reads the sidecar the listing showed (nil: too big, unreadable, not answered in time).
    private static func fetchMeta(_ r: Remote, entry: SFTP.Entry) async -> ShaderPackSyncLogic.Meta? {
        guard entry.size > 0, entry.size <= ShaderPackSyncLogic.maxMetaBytes else { return nil }
        let part = FileManager.default.temporaryDirectory.appendingPathComponent("shader-sync-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: part) }
        let cancel = CancelFlag()
        let (cfg, secret, passphrase, path) = (r.cfg, r.secret, r.passphrase, entry.path)
        let timer = DispatchWorkItem { cancel.set() }
        DispatchQueue.global().asyncAfter(deadline: .now() + quickTimeout, execute: timer)
        defer { timer.cancel() }
        let rc = await Task.detached(priority: .userInitiated) {
            cancel.bridgingToCore(partPath: nil, total: 0, progress: nil) { flag in
                SFTP.download(cfg, secret: secret, passphrase: passphrase, remote: path, part: part.path, cancel: flag)
            }
        }.value
        guard rc == 0, let data = try? Data(contentsOf: part) else { return nil }
        return ShaderPackSyncLogic.decode(data)
    }

    /// A blocking core call that takes no cancel flag, bounded: nil when it has not answered within `seconds` (it then ends by itself, its answer ignored).
    private static func bounded<T>(_ seconds: Double, _ body: @escaping () -> T) async -> T? {
        await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            let once = BoundedOnce(c)
            DispatchQueue.global(qos: .userInitiated).async { once.resume(body()) }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.resume(nil) }
        }
    }

    // MARK: Pull

    /// Before stage 3: fetches the NAS pack of this game when it is this device's key and newer than what the device has.  True when a pack now waits in Documents.
    /// Never throws, never blocks the build longer than the time limits: every failure is a line of the log, and the build goes on.
    /// `stop`: set when the user stops the build meanwhile (the fetch ends at once, nothing is left in Documents).
    static func pullBeforeBuild(titleID: String, chain: String, flags: UInt32, stop: CancelFlag, log: @escaping (String) -> Void) async -> Bool {
        guard let src = await MainActor.run(body: { source() }), !stop.isSet else { return false }
        // If NAS shader sync is enabled and the user has not explicitly turned `shader_cache_keep` off,
        // retain the CAS translation cache after stage 3 so `pushCasDelta` can upload new digests.
        await MainActor.run {
            if AppSettings.string("shader_cache_keep") == nil {
                AppSettings.set("shader_cache_keep", bool: true)
            }
        }
        // Sync per-game pso_user.tsv & CAS digest deltas first so BootRefill and stage 3 benefit from
        // pipelines discovered on other devices (e.g. iPad -> iPhone) and only missing CAS entries move.
        await syncPsoUser(src: src, titleID: titleID, log: log)
        if !chain.isEmpty, !stop.isSet {
            await pullCasDelta(src: src, chain: chain, stop: stop, log: log)
        }
        guard !stop.isSet else { return false }
        guard let key = key(titleID: titleID, chain: chain, flags: flags) else {
            log("shader pack NAS: sync skipped (AIR compiler fingerprint or pack name unavailable)")
            return false
        }
        let fm = FileManager.default
        let dest = Engine.documents.appendingPathComponent(ShaderPackSyncLogic.packFileName(key))
        if fm.fileExists(atPath: dest.path) { return false }   // a pack already waits for stage 3
        guard let r = remote(src, key: key) else {
            log("shader pack NAS: \(src.name) cannot be used (server key or password missing)")
            return false
        }
        // a pack stage 3 would not take as it is (no library of this chain, no map) does not hold a fetch back
        let local = isReady(key) ? localSummary(key) : nil
        log("shader pack NAS: looking for \(ShaderPackSyncLogic.packFileName(key)) sur \(src.name) (\(ShaderPackSyncLogic.modeFolder(key))/\(key.profile)/\(key.chain))…")
        let metaEntry: SFTP.Entry?, packEntry: SFTP.Entry?
        switch await list(r, key: key) {
        case .files(let m, let p): (metaEntry, packEntry) = (m, p)
        case .empty: (metaEntry, packEntry) = (nil, nil)
        case .timedOut:
            log("shader pack NAS: \(src.name) does not respond, sync skipped")
            return false
        case .failed(let why):
            log("shader pack NAS: could not list (\(why)), sync skipped")
            return false
        }
        var meta: ShaderPackSyncLogic.Meta?
        if let metaEntry { meta = await fetchMeta(r, entry: metaEntry) }
        if metaEntry != nil, meta == nil {
            log("[ORANGE] shader pack NAS: record \(ShaderPackSyncLogic.metaFileName(key)) cannot be read, pack ignored")
            return false
        }
        let decision = ShaderPackSyncLogic.pullDecision(key: key, local: local, remote: meta, remoteTarSize: packEntry?.size)
        switch decision {
        case .pull: break
        case .noRemote:
            log("shader pack NAS: no pack for \(key.titleID) with this compiler and this chain")
            return false
        case .incompatible:
            log("[ORANGE] shader pack NAS: the pack's record does not match this app (compiler, chain or profile), pack ignored")
            return false
        case .badRemote:
            log("[ORANGE] shader pack NAS: the pack of \(key.titleID) is missing or incomplete on \(src.name), ignored")
            return false
        case .upToDate, .keepLocal:
            log("shader pack NAS: the local pack of \(key.titleID) is up to date")
            return false
        }
        guard let meta, let packEntry, !stop.isSet else { return false }
        guard ShaderPackSyncLogic.hasRoom(packBytes: meta.size, free: freeBytes()) else {
            log("[ORANGE] shader pack NAS: not enough space for \(byteText(meta.size)) (and its installation), pack ignored")
            return false
        }
        let part = fm.temporaryDirectory.appendingPathComponent("shader-sync-\(key.titleID)-\(UUID().uuidString).tar.part")
        defer { try? fm.removeItem(at: part) }
        log("shader pack NAS: downloading \(byteText(meta.size))…")
        let cancel = CancelFlag()
        let watch = StallWatch(limit: stallTimeout)
        let (cfg, secret, passphrase, path, size) = (r.cfg, r.secret, r.passphrase, packEntry.path, meta.size)
        let rc = await Task.detached(priority: .userInitiated) {
            cancel.bridgingToCore(partPath: part.path, total: size, progress: { done, total in
                if stop.isSet || total > ShaderPackSyncLogic.maxPackBytes || done > size || watch.stalled(at: done) { cancel.set() }
            }) { flag in
                SFTP.download(cfg, secret: secret, passphrase: passphrase, remote: path, part: part.path, cancel: flag)
            }
        }.value
        guard rc == 0 else {
            log(stop.isSet ? "shader pack NAS: download stopped with the build"
                : rc == SFTP.cancelled ? "shader pack NAS: download interrupted (no data for \(Int(stallTimeout)) s), the build continues"
                : "shader pack NAS: could not download (\(Engine.lastError())), the build continues")
            return false
        }
        let got = SourceStore.liveFileSize(atPath: part.path)
        guard got == meta.size, let sha = try? ShaderPackTransfer.sha256Hex(of: part), sha == meta.sha256 else {
            log("[RED] shader pack NAS: invalid size or SHA-256 fingerprint for \(key.titleID), pack ignored")
            return false
        }
        if fm.fileExists(atPath: dest.path) || stop.isSet { return false }
        do {
            try fm.moveItem(at: part, to: dest)
        } catch {
            log("shader pack NAS: pack not put in place (\(error.localizedDescription))")
            return false
        }
        log("shader pack NAS: \(ShaderPackSyncLogic.packFileName(key)) downloaded from \(src.name) — installed at stage 3")
        await MainActor.run { RunJournal.app("shader pack NAS: \(key.titleID) fetched from \(src.name) (\(meta.shaders) shaders, \(meta.made))") }
        return true
    }

    /// The first answer of `bounded` wins (the call's or the time limit's), the other is dropped.
    private final class BoundedOnce<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var c: CheckedContinuation<T?, Never>?
        init(_ c: CheckedContinuation<T?, Never>) { self.c = c }
        func resume(_ v: T?) {
            lock.lock(); let cc = c; c = nil; lock.unlock()
            cc?.resume(returning: v)
        }
    }

    /// The progress callback's clock: stalled when `done` has not grown for `limit` seconds.
    private final class StallWatch: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Double
        private var last: Int64 = -1
        private var since = Date()
        init(limit: Double) { self.limit = limit }
        func stalled(at done: Int64) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if done != last { last = done; since = Date(); return false }
            return Date().timeIntervalSince(since) > limit
        }
    }

    // MARK: Push

    @MainActor private static var inFlight: Set<String> = []

    /// After a build that ended well: sends the game's pack to the NAS when it is whole and newer than the NAS's.  Background; a failure is a line of the journal.
    @MainActor static func pushAfterBuild(titleID: String, chain: String, flags: UInt32) {
        guard let src = source(), !chain.isEmpty else { return }
        let tid = titleID.uppercased()
        guard ShaderPackNames.isTitleID(tid), !inFlight.contains(tid) else { return }
        inFlight.insert(tid)
        let sourceId = src.id
        Task.detached(priority: .utility) {
            await syncPsoUser(src: src, titleID: tid) { line in
                Task { @MainActor in RunJournal.app(line) }
            }
            await pushCasDelta(src: src, chain: chain) { line in
                Task { @MainActor in RunJournal.app(line) }
            }
            let prepared = await preparePush(src: src, titleID: tid, chain: chain, flags: flags)
            await MainActor.run {
                guard let p = prepared else { inFlight.remove(tid); return }
                let cleanup: @MainActor () -> Void = {
                    try? FileManager.default.removeItem(at: p.folder)
                    inFlight.remove(tid)
                }
                guard UploadStore.shared.targets.contains(where: { $0.id == sourceId }) else { cleanup(); return }
                let title = String(localized: "Pack de shaders \(tid)")
                UploadStore.shared.upload(file: p.tar, kind: .shaders, title: title, components: p.tarComponents, to: sourceId) { ok in
                    guard ok, UploadStore.shared.targets.contains(where: { $0.id == sourceId }) else { cleanup(); return }
                    // the sidecar goes last: until it is there, the NAS's old one does not describe the new pack, and a fetch refuses it (size, SHA-256)
                    UploadStore.shared.upload(file: p.meta, kind: .shaders, title: title, components: p.metaComponents, to: sourceId) { ok in
                        RunJournal.app(ok ? "shader pack NAS: \(tid) sent (\(p.shaders) shaders)" : "shader pack NAS: record of \(tid) not sent")
                        cleanup()
                    }
                    if !UploadStore.shared.isRunning(file: p.meta, kind: .shaders) { cleanup() }
                }
                if !UploadStore.shared.isRunning(file: p.tar, kind: .shaders) { cleanup() }
            }
        }
    }

    private struct PreparedPush {
        let folder: URL
        let tar: URL
        let meta: URL
        let tarComponents: [String]
        let metaComponents: [String]
        let shaders: Int
    }

    private static func preparePush(src: GameSource, titleID: String, chain: String, flags: UInt32) async -> PreparedPush? {
        func note(_ s: String) async { await MainActor.run { RunJournal.app("shader pack NAS: " + s) } }
        guard let key = key(titleID: titleID, chain: chain, flags: flags) else { return nil }
        guard isReady(key), let local = localSummary(key) else { return nil }
        guard ShaderPackSyncLogic.pushDecision(key: key, local: local, remote: nil) == .push else { return nil }
        guard local.bytes <= ShaderPackSyncLogic.maxPackBytes else {
            await note("\(titleID) not sent: pack of \(byteText(local.bytes)), over the limit")
            return nil
        }
        guard let r = remote(src, key: key) else { return nil }
        var remoteMeta: ShaderPackSyncLogic.Meta?
        switch await list(r, key: key) {
        case .files(let m, _):
            if let m { remoteMeta = await fetchMeta(r, entry: m) }
        case .empty: remoteMeta = nil
        case .timedOut:
            await note("\(src.name) does not respond, \(titleID) not sent")
            return nil
        case .failed(let why):
            await note("could not list (\(why)), \(titleID) not sent")
            return nil
        }
        switch ShaderPackSyncLogic.pushDecision(key: key, local: local, remote: remoteMeta) {
        case .push: break
        case .upToDate, .notShareable: return nil
        case .remoteNewer:
            await note("\(titleID) not sent: \(src.name) has a newer pack")
            return nil
        }
        if let free = freeBytes(), free > 0, local.bytes + ShaderPackSyncLogic.freeMargin > free {
            await note("\(titleID) not sent: not enough space for the archive (\(byteText(local.bytes)))")
            return nil
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("shader-sync-\(UUID().uuidString)", isDirectory: true)
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return nil }
        var keep = false
        defer { if !keep { try? fm.removeItem(at: folder) } }
        let tar = folder.appendingPathComponent(ShaderPackSyncLogic.packFileName(key))
        var errBuf = [CChar](repeating: 0, count: 512)
        let docs = Engine.documents.path
        let rc = docs.withCString { d in key.titleID.withCString { t in key.profile.withCString { p in tar.path.withCString { o in
            ibuilder_shader_pack_export(d, t, p, o, &errBuf, Int32(errBuf.count))
        } } } }
        guard rc == 0 else {
            await note("could not export \(titleID) (\(String(cString: errBuf)))")
            return nil
        }
        // the pack may have changed while it was archived (a top-up): what is sent is described by what was read, or not sent
        guard localSummary(key) == local else { return nil }
        let size = SourceStore.liveFileSize(atPath: tar.path)
        guard size > 0, size <= ShaderPackSyncLogic.maxPackBytes, let sha = try? ShaderPackTransfer.sha256Hex(of: tar) else { return nil }
        let meta = ShaderPackSyncLogic.meta(for: key, summary: local, tarSize: size, sha256: sha)
        let metaURL = folder.appendingPathComponent(ShaderPackSyncLogic.metaFileName(key))
        do { try ShaderPackSyncLogic.encode(meta).write(to: metaURL, options: .atomic) } catch { return nil }
        let dir = ShaderPackSyncLogic.remoteDirComponents(key)
        keep = true
        return PreparedPush(folder: folder, tar: tar, meta: metaURL, tarComponents: dir + [ShaderPackSyncLogic.packFileName(key)],
                            metaComponents: dir + [ShaderPackSyncLogic.metaFileName(key)], shaders: local.shaders)
    }

    // MARK: - 6a: Differential CAS digest sync & multi-device pso_user.tsv merge

    private enum RemoteDirList {
        case files([SFTP.Entry])
        /// Folder does not exist yet on the NAS (verified by probing the source root).
        case empty
        case failed(String)
        case timedOut
    }

    /// Distinguishes a genuinely missing remote subfolder from a network/auth/timeout error so callers
    /// never treat a read failure as "remote file absent" and overwrite NAS data.
    private static func listRemoteDir(cfgBase: SFTPConfig, remoteDir: String, secret: String, passphrase: String?) async -> RemoteDirList {
        var listCfg = cfgBase
        listCfg.folder = remoteDir
        guard let result = await bounded(quickTimeout, { SFTP.list(listCfg, secret: secret, passphrase: passphrase) }) else {
            return .timedOut
        }
        switch result {
        case .success(let listing):
            return .files(listing.files)
        case .failure(let err):
            let text = err.text
            if text.lowercased().contains("no such file") { return .empty }
            guard let probe = await bounded(quickTimeout, { SFTP.listDirs(cfgBase, secret: secret, passphrase: passphrase) }) else {
                return .timedOut
            }
            if case .success = probe { return .empty }
            return .failed(text)
        }
    }

    private static func appliedDeltasURL(chain: String) -> URL {
        Engine.documents
            .appendingPathComponent("shadercache", isDirectory: true)
            .appendingPathComponent("cas-\(chain).applied-deltas.txt")
    }

    /// Merges `Documents/games/<TitleID>/pso_user.tsv` with the NAS copy (`ShaderPacks/pso/<TitleID>/pso_user.tsv`).
    /// Newly seen pipelines from another device (e.g. iPad) are merged locally so `BootRefill` and `prepare.rs` warm them.
    static func syncPsoUser(src: GameSource, titleID: String, log: @escaping (String) -> Void) async {
        guard let cfgBase = src.sftp, cfgBase.isComplete, !cfgBase.hostKey.isEmpty,
              let secret = SFTPSecrets.get(source: src.id, field: "secret"),
              let comps = ShaderDeltaSyncLogic.psoRemoteDirComponents(titleID: titleID),
              let remoteDir = ShaderPackSyncLogic.remotePath(base: cfgBase.folder, parts: comps),
              let remoteFile = ShaderPackSyncLogic.remotePath(base: cfgBase.folder, parts: comps + ["pso_user.tsv"]) else { return }
        let passphrase = SFTPSecrets.get(source: src.id, field: "passphrase")
        let tid = titleID.uppercased()
        let localURL = Engine.gameDir(tid).appendingPathComponent("pso_user.tsv")
        let localText = (try? String(contentsOf: localURL, encoding: .utf8)) ?? ""

        // Pull remote pso_user.tsv if present on the NAS; abort on any read error to avoid clobbering NAS data.
        var remoteText = ""
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("shader-sync-pso-sync-\(tid)-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: tmp) }
        switch await listRemoteDir(cfgBase: cfgBase, remoteDir: remoteDir, secret: secret, passphrase: passphrase) {
        case .files(let files):
            if let entry = files.first(where: { $0.rel == "pso_user.tsv" }) {
                guard entry.size > 0, entry.size <= Int64(ShaderDeltaSyncLogic.maxPsoBytes) else {
                    log("pso_user NAS: remote file out of bounds for \(tid), sync skipped")
                    return
                }
                let cancel = CancelFlag()
                let timer = DispatchWorkItem { cancel.set() }
                DispatchQueue.global().asyncAfter(deadline: .now() + quickTimeout, execute: timer)
                defer { timer.cancel() }
                let rc = await Task.detached(priority: .utility) {
                    cancel.bridgingToCore(partPath: nil, total: entry.size, progress: nil) { flag in
                        SFTP.download(cfgBase, secret: secret, passphrase: passphrase, remote: entry.path, part: tmp.path, cancel: flag)
                    }
                }.value
                guard rc == 0, let text = try? String(contentsOf: tmp, encoding: .utf8) else {
                    log("pso_user NAS: could not read on \(src.name) for \(tid), write canceled")
                    return
                }
                remoteText = text
            }
        case .empty:
            remoteText = ""
        case .timedOut:
            log("pso_user NAS: \(src.name) does not respond for \(tid), sync skipped")
            return
        case .failed(let why):
            log("pso_user NAS: could not list (\(why)) for \(tid), sync skipped")
            return
        }

        let merged = ShaderDeltaSyncLogic.mergePsoUser(localText: localText, remoteText: remoteText)
        if merged.changedLocal {
            try? FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(merged.mergedText.utf8).write(to: localURL, options: .atomic)
            log("pso_user NAS: \(merged.addedFromRemote) pipeline(s) merged from \(src.name) for \(tid) (total \(merged.totalRows))")
        }
        if merged.remoteMissingLocalRows, !merged.mergedText.isEmpty {
            let outTmp = FileManager.default.temporaryDirectory.appendingPathComponent("shader-sync-pso-push-\(tid)-\(UUID().uuidString).tsv")
            defer { try? FileManager.default.removeItem(at: outTmp) }
            if (try? Data(merged.mergedText.utf8).write(to: outTmp, options: .atomic)) != nil {
                let cancel = CancelFlag()
                let timer = DispatchWorkItem { cancel.set() }
                DispatchQueue.global().asyncAfter(deadline: .now() + quickTimeout, execute: timer)
                defer { timer.cancel() }
                let rc = await Task.detached(priority: .utility) {
                    cancel.bridgingToCore(partPath: nil, total: Int64(merged.mergedText.utf8.count), progress: nil) { flag in
                        SFTP.upload(cfgBase, secret: secret, passphrase: passphrase, local: outTmp.path, remote: remoteFile, cancel: flag)
                    }
                }.value
                if rc == 0 {
                    log("pso_user NAS: \(merged.totalRows) pipeline(s) sent to \(src.name) for \(tid)")
                }
            }
        }
    }

    /// Pulls any unapplied CAS delta packs (`delta-*.pack`) from `ShaderPacks/cas/<chain>/` and appends missing digests locally.
    static func pullCasDelta(src: GameSource, chain: String, stop: CancelFlag, log: @escaping (String) -> Void) async {
        guard let cfgBase = src.sftp, cfgBase.isComplete, !cfgBase.hostKey.isEmpty,
              let secret = SFTPSecrets.get(source: src.id, field: "secret"),
              let comps = ShaderDeltaSyncLogic.casRemoteDirComponents(chain: chain),
              let remoteDir = ShaderPackSyncLogic.remotePath(base: cfgBase.folder, parts: comps) else { return }
        let passphrase = SFTPSecrets.get(source: src.id, field: "passphrase")
        guard case .files(let files) = await listRemoteDir(cfgBase: cfgBase, remoteDir: remoteDir, secret: secret, passphrase: passphrase) else { return }
        let deltas = files.filter { $0.rel.hasPrefix("delta-") && $0.rel.hasSuffix(".pack") && $0.size > 0 && $0.size <= 512 * 1024 * 1024 }
        guard !deltas.isEmpty else { return }

        let casDir = Engine.documents.appendingPathComponent("shadercache", isDirectory: true)
        let packURL = casDir.appendingPathComponent("cas-\(chain).pack")
        let idxURL = casDir.appendingPathComponent("cas-\(chain).idx")
        let appliedURL = appliedDeltasURL(chain: chain)
        let hasExistingPack = FileManager.default.fileExists(atPath: packURL.path)
        var applied: Set<String> = hasExistingPack
            ? ShaderDeltaSyncLogic.parseAppliedDeltas((try? String(contentsOf: appliedURL, encoding: .utf8)) ?? "")
            : []
        var appliedChanged = false

        var totalImported = 0
        for entry in deltas.sorted(by: { $0.rel < $1.rel }) {
            if stop.isSet { break }
            let sig = ShaderDeltaSyncLogic.deltaSignature(name: entry.rel, size: entry.size)
            if applied.contains(sig) { continue }
            let part = FileManager.default.temporaryDirectory.appendingPathComponent("shader-sync-cas-delta-\(UUID().uuidString).pack")
            defer { try? FileManager.default.removeItem(at: part) }
            let cancel = CancelFlag()
            let watch = StallWatch(limit: stallTimeout)
            let rc = await Task.detached(priority: .utility) {
                cancel.bridgingToCore(partPath: part.path, total: entry.size, progress: { done, _ in
                    if stop.isSet || watch.stalled(at: done) { cancel.set() }
                }) { flag in
                    SFTP.download(cfgBase, secret: secret, passphrase: passphrase, remote: entry.path, part: part.path, cancel: flag)
                }
            }.value
            guard rc == 0 else { continue }
            // the pack is written: not while a push of an earlier build reads it (G-2.8)
            await ShaderDeltaSyncLogic.CasAccess.shared.acquire()
            let imported = try? ShaderDeltaSyncLogic.importCasDelta(deltaURL: part, packURL: packURL, idxURL: idxURL)
            await ShaderDeltaSyncLogic.CasAccess.shared.release()
            if let res = imported {
                totalImported += res.imported
                applied.insert(sig)
                appliedChanged = true
            }
        }
        if appliedChanged {
            try? FileManager.default.createDirectory(at: casDir, withIntermediateDirectories: true)
            try? Data(ShaderDeltaSyncLogic.formatAppliedDeltas(applied).utf8).write(to: appliedURL, options: .atomic)
        }
        if totalImported > 0 {
            log("CAS delta NAS: \(totalImported) new shader(s) imported into cas-\(chain).pack")
        }
    }

    /// Exports only CAS digests missing from `ShaderPacks/cas/<chain>/digests.txt` into a compact `delta-<stamp>.pack` and uploads it.
    static func pushCasDelta(src: GameSource, chain: String, log: @escaping (String) -> Void) async {
        guard let cfgBase = src.sftp, cfgBase.isComplete, !cfgBase.hostKey.isEmpty,
              let secret = SFTPSecrets.get(source: src.id, field: "secret"),
              let comps = ShaderDeltaSyncLogic.casRemoteDirComponents(chain: chain),
              let remoteDir = ShaderPackSyncLogic.remotePath(base: cfgBase.folder, parts: comps),
              let remoteManifest = ShaderPackSyncLogic.remotePath(base: cfgBase.folder, parts: comps + ["digests.txt"]) else { return }
        let passphrase = SFTPSecrets.get(source: src.id, field: "passphrase")
        let casDir = Engine.documents.appendingPathComponent("shadercache", isDirectory: true)
        let packURL = casDir.appendingPathComponent("cas-\(chain).pack")
        let idxURL = casDir.appendingPathComponent("cas-\(chain).idx")
        guard let idxData = try? Data(contentsOf: idxURL),
              let localEntries = ShaderDeltaSyncLogic.parseIndexLog(idxData),
              !localEntries.isEmpty else {
            let keepOn = await MainActor.run { AppSettings.bool("shader_cache_keep", default: false) }
            if !keepOn {
                log("CAS delta NAS: upload skipped (“Keep the translation cache” is off)")
            }
            return
        }

        var remoteDigests: Set<String> = []
        switch await listRemoteDir(cfgBase: cfgBase, remoteDir: remoteDir, secret: secret, passphrase: passphrase) {
        case .files(let files):
            if let manifestEntry = files.first(where: { $0.rel == "digests.txt" }) {
                guard manifestEntry.size > 0, manifestEntry.size <= 16 * 1024 * 1024 else {
                    log("CAS delta NAS: remote digests.txt out of bounds on \(src.name), upload canceled")
                    return
                }
                let tmpM = FileManager.default.temporaryDirectory.appendingPathComponent("shader-sync-cas-digests-\(UUID().uuidString).txt")
                defer { try? FileManager.default.removeItem(at: tmpM) }
                let cancel = CancelFlag()
                let timer = DispatchWorkItem { cancel.set() }
                DispatchQueue.global().asyncAfter(deadline: .now() + quickTimeout, execute: timer)
                defer { timer.cancel() }
                let rc = await Task.detached(priority: .utility) {
                    cancel.bridgingToCore(partPath: nil, total: manifestEntry.size, progress: nil) { flag in
                        SFTP.download(cfgBase, secret: secret, passphrase: passphrase, remote: manifestEntry.path, part: tmpM.path, cancel: flag)
                    }
                }.value
                guard rc == 0, let text = try? String(contentsOf: tmpM, encoding: .utf8) else {
                    log("CAS delta NAS: could not read digests.txt on \(src.name), upload canceled")
                    return
                }
                remoteDigests = ShaderDeltaSyncLogic.parseDigestManifest(text)
            }
        case .empty:
            remoteDigests = []
        case .timedOut:
            log("CAS delta NAS: \(src.name) does not respond, upload canceled")
            return
        case .failed(let why):
            log("CAS delta NAS: could not list (\(why)), upload canceled")
            return
        }

        let localDigests = Set(localEntries.keys)
        let missing = ShaderDeltaSyncLogic.missingOnRemote(local: localDigests, remote: remoteDigests)
        guard !missing.isEmpty else { return }

        let stamp = Int64(Date().timeIntervalSince1970)
        let deltaName = "delta-\(stamp)-\(UUID().uuidString.prefix(6)).pack"
        guard let remoteDelta = ShaderPackSyncLogic.remotePath(base: cfgBase.folder, parts: comps + [deltaName]) else { return }
        // the local copies carry TempSweepLogic's `shader-sync-` prefix (a sync killed mid-way leaves them to the launch sweep); the NAS name stays `delta-*.pack`
        let deltaTmp = FileManager.default.temporaryDirectory.appendingPathComponent("shader-sync-\(deltaName)")
        let manifestTmp = FileManager.default.temporaryDirectory.appendingPathComponent("shader-sync-digests-\(stamp)-\(UUID().uuidString.prefix(6)).txt")
        defer {
            try? FileManager.default.removeItem(at: deltaTmp)
            try? FileManager.default.removeItem(at: manifestTmp)
        }
        // read while nothing writes it: this push runs detached and the next build's pull or stage 3 may start meanwhile (G-2.8)
        await ShaderDeltaSyncLogic.CasAccess.shared.acquire()
        let exported = try? ShaderDeltaSyncLogic.exportCasDelta(packURL: packURL, idxURL: idxURL, excludeDigests: remoteDigests, deltaOutURL: deltaTmp)
        await ShaderDeltaSyncLogic.CasAccess.shared.release()
        guard let exp = exported, exp.exported > 0 else { return }

        let cancel = CancelFlag()
        let rcDelta = await Task.detached(priority: .utility) {
            cancel.bridgingToCore(partPath: nil, total: exp.bytes, progress: nil) { flag in
                SFTP.upload(cfgBase, secret: secret, passphrase: passphrase, local: deltaTmp.path, remote: remoteDelta, cancel: flag)
            }
        }.value
        guard rcDelta == 0 else { return }

        // Remember our own uploaded delta so the next `pullCasDelta` doesn't re-download it.
        let appliedURL = appliedDeltasURL(chain: chain)
        var applied = ShaderDeltaSyncLogic.parseAppliedDeltas((try? String(contentsOf: appliedURL, encoding: .utf8)) ?? "")
        applied.insert(ShaderDeltaSyncLogic.deltaSignature(name: deltaName, size: exp.bytes))
        try? FileManager.default.createDirectory(at: casDir, withIntermediateDirectories: true)
        try? Data(ShaderDeltaSyncLogic.formatAppliedDeltas(applied).utf8).write(to: appliedURL, options: .atomic)

        // only what the delta really holds: an entry the export left out (unreadable, out of bounds) must be offered again next time
        let updatedManifest = ShaderDeltaSyncLogic.formatDigestManifest(remoteDigests.union(exp.digests))
        if (try? Data(updatedManifest.utf8).write(to: manifestTmp, options: .atomic)) != nil {
            let cancelM = CancelFlag()
            let rcM = await Task.detached(priority: .utility) {
                cancelM.bridgingToCore(partPath: nil, total: Int64(updatedManifest.utf8.count), progress: nil) { flag in
                    SFTP.upload(cfgBase, secret: secret, passphrase: passphrase, local: manifestTmp.path, remote: remoteManifest, cancel: flag)
                }
            }.value
            if rcM == 0 {
                log("CAS delta NAS: \(exp.exported) new shader(s) sent (\(byteText(exp.bytes)), \(exp.skipped) already present)")
            }
        }
    }
}
