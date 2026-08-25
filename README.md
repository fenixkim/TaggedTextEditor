# TaggedTextEditor

A SwiftUI macOS editor for free text plus inline token chips (`@mentions`, `#hashtags`). Each token is a real attachment character: it selects, copies, and deletes as a unit, and popovers anchor to the glyph.

The public control is `TaggedTextEditor`. AppKit and TextKit stay inside the module.

## Requirements

- macOS 26
- Swift 6 / Xcode 26
- AppKit + SwiftUI (macOS only)

## Installation

### Swift Package Manager

In Xcode: **File → Add Package Dependencies…** and paste:

```
https://github.com/fenixkim/TaggedTextEditor.git
```

In `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/fenixkim/TaggedTextEditor.git", from: "1.0.0")
]
```

```swift
.product(name: "TaggedTextEditor", package: "TaggedTextEditor")
```

If you compile the sources into the app target (as this repo’s demo does), strings load from `Bundle.main`. SPM uses `Bundle.module`.

## Usage

```swift
import SwiftUI
import TaggedTextEditor

struct Composer: View {
    let catalog = MyCatalog()
    @State private var document = TaggedTextDocument()

    var body: some View {
        TaggedTextEditor(
            document: $document,
            kinds: catalog.kinds,
            provider: catalog
        )
        .font(.body)
        .controlSize(.regular)
    }
}
```

The host owns the data. The editor resolves tokens, draws chips, and writes back `TaggedTextDocument`.

### Catalog

```swift
struct MyCatalog: TaggedTextProviding {
    let kinds = [TaggedTextKind.mention(), TaggedTextKind.hashtag()]

    func catalog(kind: TaggedTextKind) -> [TaggedTextToken] {
        kind.id == "mention" ? people : topics
    }

    // Optional. The default implementation filters `catalog` by value and title.
    func suggestions(kind: TaggedTextKind, query: String) async -> [TaggedTextToken] {
        await search(kind: kind, query: query)
    }
}
```

- `catalog` is the source of truth for paste and Space-to-chip conversion.
- `suggestions` feeds the typing popover. A newer query cancels the in-flight task.
- Two people can share a handle (`value`) if their `id` differs. Ambiguous plain text is never auto-converted; the user has to pick from the list.

### Document

```swift
TaggedTextDocument(runs: [
    .text("Hey "),
    .token(alice),
    .text(", please review "),
    .token(swiftUI)
])
```

`plainText` flattens chips to `@alice.rivera` / `#swiftui`. Codable keeps the `id`.

## Environment

`TaggedTextEditor` reads the environment the same way `TextField` does:

| Key | Effect |
| --- | --- |
| `font`, `fontDesign`, `controlSize` | Body and chips. `.large` and `.extraLarge` actually scale (AppKit maps `.large` to regular). |
| `layoutDirection` | Paragraph, UI, and popovers. `@` / `#` drafts always scan backward in logical order. |
| `isEnabled`, `isFocused` | Editing and first responder. |
| `taggedTextStyle` | Per-kind chip tint. Color is not part of the model. |
| `taggedTextForeground` | Free-text color. |
| `taggedTextSuggestionStyle` | Typing popover. |
| `taggedTextDetailStyle` | Chip-click popover. |

```swift
TaggedTextEditor(document: $document, kinds: catalog.kinds, provider: catalog)
    .taggedTextStyle(TaggedTextStyle { kind in
        TaggedTextKindAppearance(tint: kind.id == "hashtag" ? .indigo : .pink)
    })
    .taggedTextSuggestionStyle(.automatic)
    .taggedTextDetailStyle { token in
        TaggedTextDetailView(token: token)
    }
```

Popover styles follow `ButtonStyle`: a type with `makeBody(configuration:)`, or an inline `@ViewBuilder`. `.automatic` uses `TaggedTextSuggestionListView` and `TaggedTextDetailView`.

## Localization

Module strings: People, Topics, No Matches, Show Details, Text Editor (en / es).

```swift
TaggedTextKind.mention()                          // "People" / "Personas"
TaggedTextKind.mention(menuTitle: "Team")         // host copy
TaggedTextEditor(..., emptySuggestionsText: "No matches")
```

- Xcode: `Localizable.xcstrings`
- SPM: `Resources/en.lproj` and `es.lproj`. The xcstrings catalog is excluded from the package because SPM would copy it raw.

The demo passes Spanish titles on purpose so it does not depend on the system locale.

## Drag, drop, and share

`TaggedTextDocument` is `Transferable`:

```swift
ShareLink(item: document)

someView
    .draggable(document)
    .dropDestination(for: TaggedTextDocument.self) { items, _ in
        document = items[0]
        return true
    }
```

Public UTI: `com.taggedtext.taggedtext` (JSON, `.taggedtext` extension). The demo exports it in `TaggedText/Demo/Info.plist`.

Internal copy/paste uses a different type, `com.taggedtext.document`, and carries the token `id`. Custom HTML includes `data-tagged-text` and `data-tagged-token`. Payloads are capped at 256 KB. Pasting a unique `@handle` or catalog title can recreate the chip; a homonym stays as text.

## TextKit 1

Chips are `NSTextAttachmentCell` on a hand-built `NSTextView` (`NSTextStorage` + `NSLayoutManager` + `NSTextContainer`). That is required so that:

1. Each token occupies one character (U+FFFC).
2. Backspace and selection treat the chip as an atom.
3. Popovers anchor to the glyph rectangle.

On macOS 26 a default `NSTextView` is TextKit 2 and leaves those attachments with empty bounds. Do not overlay SwiftUI on `TextEditor`, use `NSTextAttachmentViewProvider`, or host chips in `NSHostingView` on top of the text. Those paths break the anchor or the click.

The long-term destination is TextKit 2 + `NSTextAttachmentViewProvider`, once AppKit hosts those views with the same occupancy, delete, and anchor behavior. Until then, `TokenTextView.makeTextKit1View()` is the explicit TextKit 1 opt-in.

Popovers use `NSPopover.showAbove`, converting the rect into the window `contentView` (`preferredEdge: .maxY`). `NSTextView` is flipped; anchoring against the text view itself shifts the popover.

## Demo and tests

```bash
open TaggedText.xcodeproj   # scheme TaggedText
swift test
```

The demo (`DemoCatalog`) includes two `@alice.rivera` tokens with different `id`s so you can try homonyms.

## Layout

```
Package.swift
TaggedText.xcodeproj          # demo; does not consume the SPM product
TaggedText/Sources/TaggedTextEditor/
  TaggedTextEditor.swift      # public View
  TokenModels.swift           # kind, token, provider, document
  TaggedTextStyle.swift       # chip colors and popover styles
  TokenTextView.swift         # TextKit 1, draft, copy/paste
  TokenAttachmentCell.swift   # chip drawing
  TokenSuggestionUI.swift     # default lists
  TaggedTextCodec.swift       # pasteboard, HTML, Unicode
  Localizable.xcstrings
  Resources/*.lproj
TaggedText/Demo/
Tests/TaggedTextEditorTests/
```
