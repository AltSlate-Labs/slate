import Foundation

/// Lightweight, zero-polling file watcher that handles both in-place writes and atomic save-by-rename.
public final class FileWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.altslate.slate.filewatcher", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var fileDescriptor: Int32 = -1
    private var watchedURL: URL?
    private var onChange: (@Sendable () -> Void)?
    private var debounceWork: DispatchWorkItem?

    public init() {}

    deinit {
        stop()
    }

    public func watch(url: URL, onChange: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            self?.stopLocked()
            self?.watchedURL = url
            self?.onChange = onChange
            self?.armLocked()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
            self?.watchedURL = nil
            self?.onChange = nil
        }
    }

    private func armLocked() {
        guard let url = watchedURL else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileDescriptor = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib, .extend],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = src.data
            self.scheduleNotifyLocked()
            if flags.contains(.delete) || flags.contains(.rename) {
                // Atomic save replaced inode — re-arm slightly later on new inode
                self.stopLocked()
                self.queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    self?.armLocked()
                }
            }
        }
        src.setCancelHandler {
            close(fd)
        }
        source = src
        src.resume()
    }

    private func scheduleNotifyLocked() {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onChange?()
        }
        debounceWork = work
        queue.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func stopLocked() {
        debounceWork?.cancel()
        debounceWork = nil
        if let src = source {
            src.cancel()
            source = nil
            fileDescriptor = -1
        } else if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
    }
}
