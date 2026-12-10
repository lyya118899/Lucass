import SwiftUI
import UniformTypeIdentifiers

// MARK: - Config (edit here)
struct KeyRule {
    let plan: String
    let expires: Date? // nil = គ្មានកំណត់កាលបរិច្ឆេទ (Lifetime)
}

enum Cfg {
    static let base = "https://indexmakitinh.onrender.com"

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static func exp(_ isoString: String) -> Date? {
        isoFormatter.date(from: isoString)
    }

    /// Licence keys: key -> plan & expiration time
    static let keyRules: [String: KeyRule] = [
        "CADENZZA-VIP-2026": KeyRule(plan: "VIP", expires: exp("2026-12-31T23:59:59Z")),
        "CADENZZA-PRO-888":  KeyRule(plan: "PRO", expires: exp("2026-06-30T23:59:59Z")),
        "ANGKOR-SKIN-IOS":   KeyRule(plan: "IOS", expires: nil)
    ]

    static let gold = Color(red: 0.961, green: 0.769, blue: 0.318)   // #F5C451
    static let amber = Color(red: 1.0, green: 0.549, blue: 0.259)    // #FF8C42
    static let card = Color(red: 0.063, green: 0.082, blue: 0.141)   // #101524
    static let night = Color(red: 0.035, green: 0.043, blue: 0.071)  // #090B12
}

// MARK: - Background
struct AngkorSilhouette: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        let base = h * 0.93
        p.addRect(CGRect(x: 0, y: base, width: w, height: h - base))
        func tower(_ cx: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            let tiers = 4
            for i in 0..<tiers {
                let t = CGFloat(i) / CGFloat(tiers)
                let tw = width * (1 - t * 0.5)
                let th = height / CGFloat(tiers)
                p.addRect(CGRect(x: cx - tw / 2, y: base - th * CGFloat(i + 1),
                                 width: tw, height: th + 1))
            }
            let topY = base - height
            let sw = width * 0.45
            p.move(to: CGPoint(x: cx - sw / 2, y: topY))
            p.addQuadCurve(to: CGPoint(x: cx, y: topY - height * 0.45),
                           control: CGPoint(x: cx - sw / 2, y: topY - height * 0.2))
            p.addQuadCurve(to: CGPoint(x: cx + sw / 2, y: topY),
                           control: CGPoint(x: cx + sw / 2, y: topY - height * 0.2))
            p.closeSubpath()
        }
        tower(w * 0.50, w * 0.17, h * 0.50)
        tower(w * 0.33, w * 0.13, h * 0.38)
        tower(w * 0.67, w * 0.13, h * 0.38)
        tower(w * 0.18, w * 0.11, h * 0.28)
        tower(w * 0.82, w * 0.11, h * 0.28)
        return p
    }
}

struct AngkorBackground: View {
    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Cfg.night, Color(red: 0.25, green: 0.12, blue: 0.18),
                                    Cfg.amber.opacity(0.85), Cfg.gold],
                           startPoint: .top, endPoint: .bottom)
            Circle().fill(Cfg.gold.opacity(0.9)).frame(width: 140, height: 140)
                .blur(radius: 6).offset(y: -140)
            AngkorSilhouette().fill(Color.black.opacity(0.92))
                .frame(height: 320)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Helpers
struct ShareItem: Identifiable { let id = UUID(); let url: URL }

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Cfg.card.opacity(0.88))
            .overlay(RoundedRectangle(cornerRadius: 18)
                .stroke(Cfg.gold.opacity(0.35), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

struct GoldButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundColor(.black)
            .frame(maxWidth: .infinity).padding(.vertical, 13)
            .background(LinearGradient(colors: [Cfg.gold, Cfg.amber],
                                       startPoint: .leading, endPoint: .trailing))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Main view
struct ContentView: View {
    @AppStorage("licenceKey") private var savedKey = ""
    @State private var keyInput = ""
    @State private var keyErrorMessage = ""

    @State private var pickedURL: URL?
    @State private var pickedName = ""
    @State private var pickedBytes: Int64 = 0
    @State private var showImporter = false
    @State private var block = "6x6"
    @State private var shadows = "keep"
    @State private var label = ""
    @State private var busy = false
    @State private var status = "រង់ចាំឯកសារ · Waiting for a file"
    @State private var shareItem: ShareItem?

    private let blocks = ["4x4", "6x6", "8x8", "12x12"]

    private var activeRule: KeyRule? {
        let normalized = savedKey.trimmingCharacters(in: .whitespaces).uppercased()
        guard let rule = Cfg.keyRules[normalized] else { return nil }
        if let expDate = rule.expires, Date() > expDate {
            return nil
        }
        return rule
    }

    private var unlocked: Bool {
        activeRule != nil
    }

    private var plan: String {
        activeRule?.plan ?? ""
    }

    private var expiryText: String {
        guard let expDate = activeRule?.expires else { return "គ្មានកំណត់ · Lifetime" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: expDate)
    }

    private var sizeMB: Double { Double(pickedBytes) / 1_048_576.0 }

    var body: some View {
        ZStack {
            AngkorBackground()
            ScrollView {
                VStack(spacing: 14) {
                    header
                    if unlocked { studio } else { licenceCard }
                }
                .padding(16)
            }
        }
        .sheet(item: $shareItem) { ShareSheet(url: $0.url) }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.item],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let u = urls.first { pick(u) }
        }
    }

    // MARK: Sections
    private var header: some View {
        VStack(spacing: 6) {
            Image("AngkorLogo")
                .resizable()
                .scaledToFill()
                .frame(width: 84, height: 84)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Cfg.gold.opacity(0.85), lineWidth: 1.5)
                )
                .shadow(color: Cfg.amber.opacity(0.35), radius: 10)
            Text("ប្រាសាទអង្គរវត្ត")
                .font(.title3).foregroundColor(Cfg.gold)
            Text("Angkor Skin Studio")
                .font(.system(size: 30, weight: .bold, design: .serif))
                .foregroundColor(.white)
            Text("Unity3D → iOS ASTC Converter")
                .font(.footnote).foregroundColor(.white.opacity(0.8))
        }
        .padding(.top, 20)
    }

    private var licenceCard: some View {
        GlassCard {
            Text("🔑 Licence Key · លេខកូដអាជ្ញាប័ណ្ណ")
                .font(.headline).foregroundColor(Cfg.gold)
            TextField("CADENZZA-XXX-XXXX", text: $keyInput)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(12).background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .foregroundColor(.white)
            if !keyErrorMessage.isEmpty {
                Text(keyErrorMessage)
                    .font(.footnote).foregroundColor(.red)
            }
            Button("បើក · Unlock") {
                let k = keyInput.trimmingCharacters(in: .whitespaces).uppercased()
                guard let rule = Cfg.keyRules[k] else {
                    keyErrorMessage = "Key មិនត្រឹមត្រូវ · Invalid key"
                    return
                }
                if let expDate = rule.expires, Date() > expDate {
                    keyErrorMessage = "Key ផុតកំណត់ហើយ · Key expired"
                    return
                }
                savedKey = k
                keyErrorMessage = ""
            }.buttonStyle(GoldButton())
        }
    }

    private var studio: some View {
        VStack(spacing: 14) {
            GlassCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("✅ \(plan)").foregroundColor(Cfg.gold).font(.headline)
                        Text("ផុតកំណត់ · Expires: \(expiryText)")
                            .font(.caption).foregroundColor(.white.opacity(0.75))
                    }
                    Spacer()
                    Button("ប្ដូរ Key") { savedKey = ""; keyInput = "" }
                        .font(.footnote).foregroundColor(Cfg.amber)
                }
                Button("🔄 ដាស់ Server") { Task { await wake() } }
                    .buttonStyle(GoldButton()).disabled(busy)
            }

            GlassCard {
                Text("📂 ឯកសារ · File").font(.headline).foregroundColor(Cfg.gold)
                Button("ជ្រើសរើស .unity3d / .zip") { showImporter = true }
                    .buttonStyle(GoldButton()).disabled(busy)
                if pickedURL != nil {
                    Text("\(pickedName)\n\(String(format: "%.2f", sizeMB)) MB")
                        .foregroundColor(.white).font(.callout)
                    if sizeMB > 80 {
                        Text("⚠️ ឯកសារធំ (~86 MB ដូច Archive.zip): Render ឥតគិតថ្លៃមាន RAM 512 MB អាចដាច់។ សូមបំបែក zip ជាផ្នែកតូចៗ (<40 MB) ឬប្រើ 8x8/12x12។\nLarge file: on the 512 MB free tier, split the zip into smaller parts.")
                            .font(.footnote).foregroundColor(Cfg.amber)
                    } else if sizeMB > 25 {
                        Text("ℹ️ ឯកសារធំ (~28.9 MB ដូច ArtResource.unity3d): អាចយឺត រង់ចាំ 2–5 នាទី។ ប្រើ 8x8 ដើម្បីកាត់បន្ថយ RAM។\nBig bundle: expect a few minutes; 8x8 uses less RAM.")
                            .font(.footnote).foregroundColor(.white.opacity(0.85))
                    }
                }
            }

            GlassCard {
                Text("⚙️ ការកំណត់ · Settings").font(.headline).foregroundColor(Cfg.gold)
                Text("ASTC Block").font(.footnote).foregroundColor(.white.opacity(0.7))
                Picker("ASTC", selection: $block) {
                    ForEach(blocks, id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented)
                Text("Shadows").font(.footnote).foregroundColor(.white.opacity(0.7))
                Picker("Shadows", selection: $shadows) {
                    Text("keep").tag("keep"); Text("strip").tag("strip")
                }.pickerStyle(.segmented)
                TextField("ឈ្មោះស្គីន · Skin label (optional)", text: $label)
                    .padding(12).background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .foregroundColor(.white)
            }

            GlassCard {
                Button(busy ? "កំពុងបម្លែង… Converting…" : "🚀 បម្លែង · Convert") {
                    Task { await convert() }
                }
                .buttonStyle(GoldButton())
                .disabled(busy || pickedURL == nil)
                if busy { ProgressView().tint(Cfg.gold) }
                Text(status).font(.footnote).foregroundColor(.white.opacity(0.9))
            }
        }
    }

    // MARK: Actions
    private func pick(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        guard ext == "zip" || ext == "unity3d" else { status = "❌ ជ្រើសរើសបានតែ .zip ឬ .unity3d"; return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Copy into app sandbox so the file stays readable later.
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            let size = (try FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value ?? 0
            pickedURL = dest; pickedName = url.lastPathComponent; pickedBytes = size
            status = "ជ្រើសរើសរួច · File ready"
        } catch {
            status = "❌ អានឯកសារមិនបាន · \(error.localizedDescription)"
        }
    }

    private func wake() async {
        busy = true; status = "កំពុងដាស់ server… (អាចចំណាយ ~50 វិនាទី)"
        defer { busy = false }
        guard let url = URL(string: Cfg.base + "/health") else { return }
        var req = URLRequest(url: url); req.timeoutInterval = 120
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            status = code == 200 ? "✅ Server ready" : "⚠️ Server HTTP \(code)"
        } catch { status = "❌ \(error.localizedDescription)" }
    }

    private func buildBody(file: URL, boundary: String) throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString).body")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let w = try FileHandle(forWritingTo: out)
        defer { try? w.close() }
        func field(_ n: String, _ v: String) {
            w.write(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(n)\"\r\n\r\n\(v)\r\n".utf8))
        }
        field("target_platform", "ios")
        field("shadows", shadows)
        field("astc_block_size", block)
        field("shader_remap", "")
        w.write(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(pickedName)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        let r = try FileHandle(forReadingFrom: file)
        defer { try? r.close() }
        while true {
            let chunk = r.readData(ofLength: 1_048_576)
            if chunk.isEmpty { break }
            w.write(chunk)
        }
        w.write(Data("\r\n--\(boundary)--\r\n".utf8))
        return out
    }

    private func convert() async {
        guard let src = pickedURL else { return }
        busy = true
        status = "កំពុងផ្ទុកឡើង & បម្លែង… Uploading & converting (សូមរង់ចាំ)"
        defer { busy = false }
        let boundary = "Boundary-\(UUID().uuidString)"
        do {
            let body = try buildBody(file: src, boundary: boundary)
            defer { try? FileManager.default.removeItem(at: body) }
            var req = URLRequest(url: URL(string: Cfg.base + "/convert")!)
            req.httpMethod = "POST"
            req.timeoutInterval = 1800
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 1800
            cfg.timeoutIntervalForResource = 3600
            let (data, resp) = try await URLSession(configuration: cfg).upload(for: req, fromFile: body)
            guard let http = resp as? HTTPURLResponse else { status = "❌ No response"; return }
            guard http.statusCode == 200 else {
                let msg = String(data: data.prefix(300), encoding: .utf8) ?? ""
                status = "❌ HTTP \(http.statusCode): \(msg)"
                return
            }
            let stem = (pickedName as NSString).deletingPathExtension
            let prefix = label.trimmingCharacters(in: .whitespaces)
            let outName = (prefix.isEmpty ? "" : prefix + "_") + stem + "_converted.zip"
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let dest = docs.appendingPathComponent(outName)
            try? FileManager.default.removeItem(at: dest)
            try data.write(to: dest)
            let mb = String(format: "%.2f", Double(data.count) / 1_048_576.0)
            status = "✅ រួចរាល់ · Saved \(outName) (\(mb) MB)"
            shareItem = ShareItem(url: dest)
        } catch {
            status = "❌ \(error.localizedDescription)"
        }
    }
}
