import Foundation

@main
struct EngineCheck {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2, let current = Engine(CommandLine.arguments[1]) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let release = try await EngineRelease.fetch()
            if release.engine > current {
                print(release.engine.name)
                print(release.file)
                print(release.sha1)
                print(release.bytes)
            }
        } catch {
            FileHandle.standardError.write(Data("更新の一覧を確認できませんでした。\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
