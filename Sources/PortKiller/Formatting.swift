import SwiftUI

// MARK: - Numbers

func cpuTint(_ cpu: Double) -> Color {
    switch cpu {
    case ..<15: return .secondary
    case ..<60: return .orange
    default: return .red
    }
}

/// Total physical RAM, so memory can be shown as a share of the machine and not just a number.
let physicalMemoryMB = Double(ProcessInfo.processInfo.physicalMemory) / 1024 / 1024

func memorySize(_ mb: Double) -> String {
    mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
}

func memoryText(_ mb: Double) -> String {
    let size = memorySize(mb)
    let share = mb / physicalMemoryMB * 100
    let percent = share < 1 ? String(format: "%.1f%%", share) : String(format: "%.0f%%", share)
    return "\(size) · \(percent)"
}

/// Disk space the way Finder writes it, in thousands.
func diskSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// "3d", "5h", "12m": short enough to sit next to a name.
func shortDuration(_ seconds: TimeInterval) -> String {
    switch seconds {
    case ..<60: return "<1m"
    case ..<3600: return "\(Int(seconds / 60))m"
    case ..<86_400: return "\(Int(seconds / 3600))h"
    default: return "\(Int(seconds / 86_400))d"
    }
}

/// "2 days, 4 hours" for the details panel.
func longDuration(_ seconds: TimeInterval) -> String {
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .full
    formatter.maximumUnitCount = 2
    formatter.allowedUnits = seconds >= 60 ? [.day, .hour, .minute] : [.second]
    return formatter.string(from: max(seconds, 1)) ?? ""
}

func startedText(_ date: Date) -> String {
    let style: Date.FormatStyle = Calendar.current.isDateInToday(date)
        ? .dateTime.hour().minute()
        : .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()
    return date.formatted(style)
}

// MARK: - Brand colours

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Brand colours, adjusted where the real one would vanish against one of the two themes.
private let brandTints: [String: Color] = [
    "Next.js": .primary, "Deno": .primary, "Ollama": .primary,
    "Vite": Color(hex: 0x646CFF), "Turbopack": Color(hex: 0x646CFF),
    "Nuxt": Color(hex: 0x00DC82), "Astro": Color(hex: 0xFF5D01),
    "Remix": Color(hex: 0x3992FF), "React Router": Color(hex: 0x3992FF),
    "Gatsby": Color(hex: 0x9D7CBF), "Storybook": Color(hex: 0xFF4785),
    "Vitest": Color(hex: 0xFCC72B), "Jest": Color(hex: 0xC63D14),
    "Playwright": Color(hex: 0x2EAD33), "Cypress": Color(hex: 0x00C689),
    "Webpack": Color(hex: 0x4A90D9), "Rollup": Color(hex: 0xEC4A3F),
    "esbuild": Color(hex: 0xFFCF00), "Turborepo": Color(hex: 0xEF4444),
    "Tailwind": Color(hex: 0x38BDF8), "nodemon": Color(hex: 0x76D04B),
    "tsc --watch": Color(hex: 0x3178C6), "ts-node": Color(hex: 0x3178C6),
    "tsx": Color(hex: 0x3178C6), "Expo": Color(hex: 0x4630EB),
    "React Native": Color(hex: 0x61DAFB), "Metro": Color(hex: 0x61DAFB),
    "Wrangler": Color(hex: 0xF38020), "Cloudflare": Color(hex: 0xF38020),
    "Serverless": Color(hex: 0xFD5750),
    "ngrok": Color(hex: 0x5C6AC4), "Firebase": Color(hex: 0xFFA000),
    "Supabase": Color(hex: 0x3ECF8E), "Sanity": Color(hex: 0xF03E2F),
    "Prisma": Color(hex: 0x5A67D8), "Drizzle": Color(hex: 0xC5F74F),
    "Postgres": Color(hex: 0x4A87BE), "MySQL": Color(hex: 0xE48E00),
    "MongoDB": Color(hex: 0x47A248), "Redis": Color(hex: 0xDC382D),
    "Docker": Color(hex: 0x2496ED), "Colima": Color(hex: 0x2496ED),
    "Django": Color(hex: 0x0C9D58), "Flask": Color(hex: 0x30A3A3),
    "FastAPI": Color(hex: 0x05998B), "Uvicorn": Color(hex: 0x05998B),
    "Gunicorn": Color(hex: 0x298F44), "Python http": Color(hex: 0x4B8BBE),
    "Rails": Color(hex: 0xCC0000), "Puma": Color(hex: 0xCC0000),
    "Jekyll": Color(hex: 0xCC0000), "Laravel": Color(hex: 0xFF2D20),
    "PHP server": Color(hex: 0x7A86B8), "Gradle": Color(hex: 0x1BA8CB),
    "npm": Color(hex: 0xCB3837), "pnpm": Color(hex: 0xF9AD00),
    "yarn": Color(hex: 0x2C8EBB), "Bun": Color(hex: 0xF472B6),
    "air (Go)": Color(hex: 0x00ADD8), "cargo watch": Color(hex: 0xDEA584),
]

func brandTint(_ label: String) -> Color { brandTints[label] ?? .accentColor }
