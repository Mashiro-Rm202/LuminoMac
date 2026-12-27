import Foundation

enum Anime4KManager {
    private static let shaderDirectoryCandidates: [URL] = {
        var dirs: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            dirs.append(resURL.appendingPathComponent("Shaders"))
            dirs.append(resURL.appendingPathComponent("shaders"))
        }
        let execDir = Bundle.main.executableURL?.deletingLastPathComponent()
        if let execDir {
            dirs.append(execDir.appendingPathComponent("Shaders"))
            dirs.append(execDir.appendingPathComponent("../Resources/Shaders").standardizedFileURL)
            // SwiftPM debug/release build path fallback -> project Resources/Shaders
            dirs.append(execDir.appendingPathComponent("../../../Resources/Shaders").standardizedFileURL)
            dirs.append(execDir.appendingPathComponent("../../../../Resources/Shaders").standardizedFileURL)
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        dirs.append(cwd.appendingPathComponent("Resources/Shaders"))
        dirs.append(cwd.appendingPathComponent("LuminoMac/Resources/Shaders"))
        return dirs
    }()

    static func locateShaderDirectory() -> URL? {
        let fm = FileManager.default
        for dir in shaderDirectoryCandidates {
            let probe = dir.appendingPathComponent("Anime4K_Clamp_Highlights.glsl")
            if fm.fileExists(atPath: probe.path) {
                return dir
            }
        }
        return nil
    }

    static func shaderChain(mode: Anime4KMode, videoWidth: Int = 0, videoHeight: Int) -> [String] {
        guard mode != .off, let dir = locateShaderDirectory() else {
            return []
        }

        // Scope films often have their black bars cropped (3840×1600).
        let near4K = videoWidth >= 3200 || videoHeight >= 1800
        let files: [String]
        switch mode {
        case .off:
            files = []
        case .realVideo:
            // Native 4K live-action already has full detail; apply CAS sharpening only for < 4K sources
            files = near4K ? [] : ["Lumino_RealVideo_CAS.glsl"]
        case .performance:
            if near4K {
                // Near 4K source: only run highlight clamp to avoid frame drops
                files = ["Anime4K_Clamp_Highlights.glsl"]
            } else {
                files = [
                    "Anime4K_Clamp_Highlights.glsl",
                    "Anime4K_Restore_CNN_S.glsl",
                    "Anime4K_Upscale_CNN_x2_S.glsl"
                ]
            }
        case .quality:
            if near4K {
                files = ["Anime4K_Clamp_Highlights.glsl"]
            } else {
                files = [
                    "Anime4K_Clamp_Highlights.glsl",
                    "Anime4K_Restore_CNN_M.glsl",
                    "Anime4K_Upscale_CNN_x2_M.glsl"
                ]
            }
        }

        let fm = FileManager.default
        let resolved = files.map { dir.appendingPathComponent($0).path }
        guard resolved.allSatisfy({ fm.fileExists(atPath: $0) }) else {
            return []
        }
        return resolved
    }
}
