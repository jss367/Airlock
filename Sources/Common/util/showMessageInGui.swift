import Foundation

func showMessageInGui(filenameIfConsoleApp: String, title: String, message: String) {
    let titleAndMessage = "##### \(title) #####\n\n" + message
    if isCli {
        print(titleAndMessage)
    } else {
        // `die` calls this before it restores the windows parked in screen corners. Dying here again, because the
        // file can't be written, would recurse until the stack overflows and never restore them
        let cachesDir = URL(filePath: "/tmp/dev.airlock/")
        let file = cachesDir.appending(component: filenameIfConsoleApp)
        do {
            try FileManager.default.createDirectory(at: cachesDir, withIntermediateDirectories: true)
            try (titleAndMessage + "\n").write(to: file, atomically: true, encoding: .utf8)
        } catch {
            eprint("Can't write \(file.path): \(error.localizedDescription)\n\n\(titleAndMessage)")
            return
        }
        file.absoluteURL.open(with: URL(filePath: "/System/Applications/Utilities/Console.app"))
    }
}
