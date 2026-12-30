import SwiftUI

struct RuleEditor: View {
    @Binding var settings: Settings
    let media: Media?

    private func matchHint(_ rule: Rule, in media: Media) -> String {
        let tracks = media.tracks.filter { $0.kind == rule.kind }
        let targets = tracks.enumerated().compactMap { offset, track -> String? in
            let first = settings.rules.first { $0.matches(track, offset + 1) }
            return first?.id == rule.id ? "#\(track.id)" : nil
        }
        let label = targets.isEmpty ? "No matching tracks" : "Targets " + targets.joined(separator: ", ")
        var filters = rule
        filters.position = 0
        if rule.position > 0 && tracks.filter({ filters.matches($0, 0) }).count > 1 {
            return label + " in the selected file. Multiple tracks share these filters, so position limits the rule to \(rule.kind.lowercased()) track \(rule.position) in each file."
        }
        return label + " in the selected file."
    }

    var body: some View {
        Panel("Batch rules", "list.bullet.indent") {
            Text("The first matching rule wins for each embedded track. Empty filters match any value. Unmatched tracks use the current workflow.")
                .foregroundStyle(.secondary)
            if settings.mode != "Quick Edit" || !settings.languages.isEmpty {
                field("Preferred language order", $settings.languages, "eng, hun, spa")
            }
            HStack {
                Button { settings.rules.append(Rule()) } label: { Label("Audio rule", systemImage: "plus") }
                Button { settings.rules.append(Rule(kind: "Subtitle")) } label: { Label("Subtitle rule", systemImage: "plus") }
            }
        }
        ForEach($settings.rules) { $rule in
            let index = settings.rules.firstIndex(where: { $0.id == rule.id }) ?? 0
            Panel("Rule \(index + 1) · \(rule.kind)", rule.kind == "Audio" ? "waveform" : "captions.bubble") {
                HStack {
                    Text("Match").fontWeight(.semibold)
                    Spacer()
                    Button { settings.rules.swapAt(index, index - 1) } label: { Image(systemName: "arrow.up") }
                        .disabled(index == 0).help("Move up")
                    Button { settings.rules.swapAt(index, index + 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(index + 1 >= settings.rules.count).help("Move down")
                    Button(role: .destructive) { settings.rules.removeAll { $0.id == rule.id } } label: {
                        Image(systemName: "trash")
                    }.help("Delete rule")
                }
                if let media {
                    Label(matchHint(rule, in: media), systemImage: "scope").foregroundStyle(.secondary)
                }
                RuleFields(rule: $rule, quick: settings.mode == "Quick Edit")
            }
        }
    }
}

private struct RuleFields: View {
    @Binding var rule: Rule
    let quick: Bool
    private var stereo: Bool { ["Convert to stereo", "Add stereo"].contains(rule.action) }
    private var actions: [String] {
        if quick { return ["Rename", "Keep"] }
        return ["Rename", "Keep", "Remove", "Copy"] + (rule.kind == "Audio" ? ["Convert to stereo", "Add stereo"] : [])
    }

    var body: some View {
        field("Language", $rule.language, "eng")
        field("Title contains", $rule.contains, "Commentary")
        field("Codec", $rule.codec, rule.kind == "Audio" ? "ac3" : "subrip")
        choice("Flag", $rule.flag, ["Any", "Default", "Forced"])
        number("Position within type · 0 matches all", $rule.position, 0...100)
        Divider()
        choice("Action", $rule.action, actions)
        if !actions.contains(rule.action) {
            Text("Choose a compatible action for this workflow.").foregroundStyle(.orange)
        }
        if rule.action == "Remove" {
            Text("To allow multiple removals per file, enter * in Language or Codec. Check the preview before starting.").foregroundStyle(.orange)
        } else {
            if stereo {
                choice("Stereo codec", $rule.outputCodec, ["Profile"] + audioCodecs)
                if rule.outputCodec != "FLAC" { number("Bitrate (kb/s) · 0 uses profile", $rule.bitrate, 0...512) }
            }
            field("New title", $rule.title, "{language} {codec} {channels}")
            field("New language", $rule.newLanguage, "Three-letter code")
            choice("Default", $rule.defaultFlag, ["Keep", "On", "Off"])
            choice("Forced", $rule.forcedFlag, ["Keep", "On", "Off"])
            if !quick || rule.priority != 0 { number("Output priority · higher comes first", $rule.priority, 0...100) }
        }
    }
}
