"""Instrument the actual router in an archived, simulator-only checkout."""
from pathlib import Path
root = Path('ChatXApp/iOSApp')
app = root / 'ChatXApp.swift'
app.write_text('import SwiftUI\nimport UIKit\n' + app.read_text()[app.read_text().index('struct DarkKeyboard:'):])
path = root / 'Features/GlobalCompanion/GlobalCompanionPrototypeView.swift'
s = path.read_text()

def edit(start, end, replacement, after=''):
    global s
    i = s.index(start, s.index(after))
    j = s.index(end, i + len(start))
    s = s[:i] + replacement + s[j:]

# Suppress account, billing, inbox, voice, and story operations. Real public catalog
# synchronization is triggered once on the clean install, never on the cold starts.
edit('        .task {\n            // One-time cleanup:', '        // Any upgrade-gated',
     '        .task { await checkUI() }\n')
edit('        .task(id: [proactive.account', '        .alert("Delete this conversation?', '', 'private struct ChatListScreen:')
edit('        .task(id: companion.id)', '        .onDisappear {', '''
        .task {
            let mode = ProcessInfo.processInfo.arguments.last
            if mode == "-Keyboard" || mode == "-Multiline" {
                try? await Task.sleep(for: .milliseconds(650))
                isMessageFieldFocused = true
                if mode == "-Multiline" { inputText = "One more song before you close?\\nI can wait." }
            }
        }
''', 'private struct ChatConvoScreen:')
edit('        .task(id: companion.id)', '        .onChange(of: runtime.topUpPromptCount)', '''
        .task { isTextInputMode = true; inputText = "Hello, Ivy" }
''', 'private struct Live2DRoomScreen:')
edit('    static var accountID: String? {', '    /// Late-result guard', '    static var accountID: String? { "ui26-local" }\n', 'enum AccountLocalCache {')
s = s.replace('private func refreshPublicCatalog()', 'fileprivate func refreshPublicCatalog()')
s = s.replace('            Task { await runtime.syncAdoptedDeletions() }', '')
s = s.replace('    @State private var isSearchExpanded = false',
              '    @State private var isSearchExpanded = ProcessInfo.processInfo.arguments.contains("-Search")')
# Hold the rotating hero at the reported official Dorian card when present.
s = s.replace('return pool[dayNumber % pool.count]', 'return pool.first { $0.profile.id == "dorian" } ?? pool[dayNumber % pool.count]')
s = s.replace('    private let thumbnails = NSCache', '    var decodeCount = 0\n    private let thumbnails = NSCache')
for cache in ('thumbnails', 'portraits'):
    s = s.replace('            ' + cache + '.setObject(', '            decodeCount += 1\n            ' + cache + '.setObject(')
path.write_text(s + '\n' + Path('ci/UI26Fixture.swift').read_text())
