#!/usr/bin/env python3
"""Generates iPad/Sources/SakuraCord/Generated from the macOS app's sources.

The iOS and iPadOS build compiles the real macOS app. Sources/AppKit implements the AppKit
API on UIKit; this script handles the few differences that are pure syntax, and
iPad/Overrides/<relative path> replaces a macOS file outright where the platforms
genuinely differ. Files are only rewritten when their content changes, so
incremental builds stay incremental.
"""
import pathlib
import re
import shutil
import sys

IPAD = pathlib.Path(__file__).resolve().parent.parent
MAC = IPAD.parent / "App/Sources/SakuraCord"
OUT = IPAD / "Sources/SakuraCord/Generated"
OVERRIDES = IPAD / "Overrides"
CATALOG = IPAD / "Sources/SakuraCord/Resources/Assets.xcassets"
FOLDERS = ["App", "Benchmarks", "Models", "Services", "Support", "Views"]

# UIKit declares these non-optional; AppKit declares them optional.
NON_OPTIONAL = r"layer|textStorage|layoutManager|textContainer"
REMOVED_IMPORTS = re.compile(r"^(@preconcurrency )?import (Sparkle|ServiceManagement)\n", re.M)
RULES = [
    # Fixed panel sizes that may be larger than the window; PadLayout caps them to it.
    (re.compile(r"(?<![A-Za-z])width: (InterfaceScale[.]metric\([3-9][0-9]{2}\))"), r"width: PadLayout.fitWidth(\1)"),
    (re.compile(r"(?<![A-Za-z])height: (InterfaceScale[.]metric\((?:3[6-9]|[4-9][0-9])[0-9]\))"), r"height: PadLayout.fitHeight(\1)"),
    # UITextView keeps its first layout manager, so a custom one is passed in at creation.
    (re.compile(r"TextView\(usingTextLayoutManager: false\)\n\s*textView[.]textContainer[?][.]replaceLayoutManager\((\w+\(\))\)"),
     r"TextView(layoutManager: \1)"),
    (re.compile(r"of: NSApplication[.]shared,(\s*)for: NSApplication[.]"), lambda m: f"of: UIApplication.shared,{m.group(1)}for: UIApplication."),
    (re.compile(r"\b(\w*[sS]croll(?:View)?[?]?)[.]contentSize\b"), lambda m: f"{m.group(1)}.nsContentSize"),
    (re.compile(r"\bproposal[.](width|height) *[?][?]"), lambda m: f"proposal.finite{m.group(1).capitalize()} ??"),
    (re.compile(r"\bCTLineCreateWithAttributedString\("), "AKCTLineCreate("),
    (re.compile(r"\bCTFramesetterCreateWithAttributedString\("), "AKCTFramesetterCreate("),
    (re.compile(r"\bCTTypesetterCreateWithAttributedString\("), "AKCTTypesetterCreate("),
    (re.compile(r"[.]applying\(\s*(?:NSImage[.]SymbolConfiguration|[.]init)\(\s*paletteColors:\s*"), ".ak_applying(NSImage.SymbolConfiguration.ak_palette("),
    (re.compile(r"(?:NSImage[.]SymbolConfiguration|[.]init)\(\s*paletteColors:\s*"), "NSImage.SymbolConfiguration.ak_palette("),
    (re.compile(r"^(@preconcurrency )?import AppKit$", re.M), "import AppKitShim"),
    (re.compile(r"\bAppKit[.]"), "AppKitShim."),
    (re.compile(r"\[[.]withSecurityScope[^\]]*\]"), "[]"),
    (re.compile(rf"\b({NON_OPTIONAL})\?(?=[.\[])"), r"\1"),
    (re.compile(r"\.selectedRange\(\)"), ".nsSelectedRange()"),
    (re.compile(r"\.nextResponder"), ".next"),
    (re.compile(r"(?<![.\w])nextResponder\b"), "next"),
    (re.compile(r"\brenderer[.]nsImage\b"), "renderer.uiImage"),
    (re.compile(r"guard let (\w+) = NSApp else [{] return (?:nil )?[}]"), lambda m: f"let {m.group(1)}: NSApplication = NSApp"),
    (re.compile(r"[.]identifier[?][.]rawValue\b"), ".identifier"),
    (re.compile(r"[.]window[?][.]screen[?][.]"), ".window?.screen."),
    (re.compile(r"(let screen = )(\w+[.]screen)(?=\s*(?:,|else\b|\{))"), lambda m: f"{m.group(1)}Optional({m.group(2)})"),
    (re.compile(r"override var wantsUpdateLayer"), "var wantsUpdateLayer"),
    (re.compile(r"(\blet \w+ = )(\w+[.]layer)(?=\s*(?:,|else\b|\{))"), lambda m: f"{m.group(1)}Optional({m.group(2)})"),
    (re.compile(r"(?<![A-Za-z_.])(textContainerInset)(?![A-Za-z_])"), "nsTextContainerInset"),
    (re.compile(r"[.]textContainerInset(?![A-Za-z_])"), ".nsTextContainerInset"),
    (re.compile(r"(?<![A-Za-z_])((?:[a-zA-Z]*[tT]extView|[a-zA-Z]*[Ff]ield|search)[?]?)[.]delegate(?![A-Za-z_])"), lambda m: m.group(1) + ".nsDelegate"),
    (re.compile(r"\[[.]withSecurityScope\]"), "[]"),
    (re.compile(r"(bookmarkData[(]\s*options: )[.]withSecurityScope"), lambda m: m.group(1) + "[]"),
    (re.compile(r"[.]withSecurityScope"), ".withoutUI"),
    (re.compile(r"((?:guard|if|,)\s+let )(textStorage|layoutManager|textContainer|layer)(?=\s*(?:,|else\b|\{))"), lambda m: f"{m.group(1)}{m.group(2)} = Optional({m.group(2)})"),
    (re.compile(r"((?:guard|if|,)\s+let \w+ = )(\w*[tT]extView\.(?:textStorage|layoutManager|textContainer))(?=\s*(?:,|else\b|\{|$))", re.M), lambda m: f"{m.group(1)}Optional({m.group(2)})"),
    (re.compile(r"override (func (?:draggingEntered|draggingUpdated|draggingExited|draggingEnded|prepareForDragOperation|performDragOperation|concludeDragOperation|wantsPeriodicDraggingUpdates|resize\(withOldSuperviewSize oldSize: NSSize\)\s*(?=[{])|__none__)\()"), lambda m: m.group(1)),
    (re.compile(r"(@Entry var \w+: [^=\n]+\?)[ ]*$", re.M), lambda m: m.group(1) + " = nil"),
    (re.compile(r"(?<![.\w])selectedRange\(\)"), "nsSelectedRange()"),
    (re.compile(r"^import PhotosUI$", re.M), "import PhotosUI\nimport _PhotosUI_SwiftUI"),
    (re.compile(r"^import AVKit$", re.M), "import AVKit\nimport _AVKit_SwiftUI"),
    (re.compile(r"^import Translation$", re.M), "import Translation\nimport _Translation_SwiftUI"),
    (re.compile(r"(coordinator(?: _)?: )\(\)"), lambda m: m.group(1) + "Coordinator"),
    (re.compile(r"\\.openSettings\b"), lambda m: "\\.nsOpenSettings"),
    (re.compile(r"(?<![.\w])ContentMode\b"), "SwiftUI.ContentMode"),
    (re.compile(r"[.]screen[?][.]visibleFrame"), ".screen.visibleFrame"),
    (re.compile(r"selectedValue[.]rangeValue"), "selectedValue"),
    (re.compile(r"override func (view(?:Did|Will)(?:Appear|Disappear))\(\)"), lambda m: f"override func {m.group(1)}(_ animated: Bool)"),
    (re.compile(r"super[.](view(?:Did|Will)(?:Appear|Disappear))\(\)"), lambda m: f"super.{m.group(1)}(animated)"),
    (re.compile(r"override func viewDidLayout\(\)"), "override func viewDidLayoutSubviews()"),
    (re.compile(r"super[.]viewDidLayout\(\)"), "super.viewDidLayoutSubviews()"),
    (re.compile(r"guard let copy = event[.]cgEvent.*?return NSEvent\(cgEvent: copy\) [?][?] event", re.S), "return event"),
    (re.compile(r"[.]toggleStyle\([.]checkbox\)"), ".toggleStyle(NSCheckboxToggleStyle())"),
    (re.compile(r"override func (accessibility[A-Z]\w*|isAccessibilityElement)\("), lambda m: f"func nsa_{m.group(1)}("),
    (re.compile(r"super[.]accessibilityChildren\(\)"), "Optional<[Any]>.none"),
    (re.compile(r"super[.]accessibilityPerformPress\(\)"), "false"),
    (re.compile(r"[.](accessibility(?:Children|Frame|PerformPress|ActionNames|IsIgnored|VisibleRows|Value|Rows|Role|Label|CustomActions|Parent|Help|Title|Identifier)|isAccessibilityElement)\(\)"), lambda m: f".nsa_{m.group(1)}()"),
    (re.compile(r"(?<![\w.])(accessibility(?:Children|Frame|PerformPress|ActionNames|IsIgnored|VisibleRows|Value|Rows|Role|Label|CustomActions|Parent|Help|Title|Identifier)|isAccessibilityElement)\(\)"), lambda m: f"nsa_{m.group(1)}()"),
    (re.compile(r"override var isOpaque: Bool [{] (\w+) [}]"), lambda m: f"override var isOpaque: Bool {{ get {{ {m.group(1)} }} set {{}} }}"),
    (re.compile(r"let (\w+) = NSImage\(size: ([^\n]+)\)\s*\1[.]addRepresentation\((\w+)\)(?!\s*\1[.]alignmentRect)"), lambda m: f"let {m.group(1)} = NSImage(representation: {m.group(3)}, size: {m.group(2)})"),
    (re.compile(r"\bNSValue\(size:"), "NSValue(cgSize:"),
    (re.compile(r"\bNSValue\(point:"), "NSValue(cgPoint:"),
    (re.compile(r"playerLayer[.]autoresizingMask = \[.*?\]", re.S), "_ = ()"),
    (re.compile(r"[.]withSymbolicTraits\("), ".nsWithSymbolicTraits("),
    (re.compile(r"progressIndicator[.]style = "), "progressIndicator.nsStyle = "),
    (re.compile(r"[.]buttonStyle\([.]link\)"), ".buttonStyle(NSLinkButtonStyle())"),
    (re.compile(r"(_ control: )NSControl(, textView:)"), lambda m: f"{m.group(1)}UIControl{m.group(2)}"),
    (re.compile(r"NSTextContainer\(\s*containerSize:"), "NSTextContainer(size:"),
    (re.compile(r"(?<!Metrics)[.]containerSize\b"), ".size"),
    (re.compile(r"for: [.]windowToolbar"), "for: .navigationBar"),
    (re.compile(r"[.]gesture\(WindowDragGesture\(\)\)"), ""),
    (re.compile(r"let image = NSImage\(size: (NSSize\([^)]*\))\)\s*image[.]lockFocus\(\)"), lambda m: f"let image = NSImage(size: {m.group(1)}, flipped: true) {{ _ in"),
    (re.compile(r"image[.]unlockFocus\(\)"), "return true }"),
    (re.compile(r"image[.]size = (NSSize\([^)]*\))\s*return image"), lambda m: f"return image.ak_resized(to: {m.group(1)})"),
    (re.compile(r"\s*[.]windowResizeBehavior\([.]\w+\)"), ""),
    (re.compile(r"window[.]toolbarStyle = [.]\w+"), "_ = window"),
    (re.compile(r"private func centerWindow\(\) [{].*?\n        [}]\n", re.S), "private func centerWindow() {}\n"),
    (re.compile(r"_ = textSystemPrewarmer[.]textContentStorage"), "_ = textSystemPrewarmer.textStorage"),
    (re.compile(r"for: [.]window\)"), "for: .navigation)"),
    (re.compile(r"\bNSFont[.]systemFontSize"), "NSFont.macSystemFontSize"),
    (re.compile(r"\bNSFont[.]smallSystemFontSize"), "NSFont.macSmallSystemFontSize"),
    (re.compile(r"field[.]isEditable = (\w+)"), lambda m: f"field.isEnabled = {m.group(1)}"),
    (re.compile(r"keyWindow[?][.]screen[?][.]"), "keyWindow?.screen."),
    (re.compile(r"path[.]transform\(using: AffineTransform\(scaleByX: 1, byY: -1\)\)"), "path.apply(CGAffineTransform(scaleX: 1, y: -1))"),
    (re.compile(r"let rasterized = NSImage\(size: size\)\s*rasterized[.]addRepresentation\(representation\)\s*rasterized[.]alignmentRect = image[.]alignmentRect"), "let rasterized = NSImage(representation: representation, size: size)"),
    (re.compile(r"[.]pickerStyle\([.]radioGroup\)"), ".pickerStyle(.segmented)"),
    (re.compile(r"\s*[.]horizontalRadioGroupLayout\(\)"), ""),
    (re.compile(r"\s*[.]collapsible\(false\)"), ""),
    # Below the menu's button: these anchors are flipped here and not on macOS.
    (re.compile(r"at: NSPoint\(x: 0, y: -4\), in: (\w+)\)"), lambda m: f"at: NSPoint(x: 0, y: {m.group(1)}.bounds.maxY + 4), in: {m.group(1)})"),
    (re.compile(r"NSFont\.preferredFont\("), "NSFont.macPreferredFont("),
]


# UIView already has a `contentMode`; this view's own property means SwiftUI's.
# Shorter where the keyboard or a phone on its side leaves less room.
PICKER_FRAME = (
    re.compile(r"[.]frame\(width: ChatChromeMetrics[.]emojiPickerWidth, height: InterfaceScale[.]metric\(420\)\)"),
    ".frame(width: ChatChromeMetrics.emojiPickerWidth).frame(idealHeight: InterfaceScale.metric(420), maxHeight: InterfaceScale.metric(420))",
)

PAD_TIMELINE_INSETS = [
    (re.compile(r"(    let bottomContentInset: CGFloat\n)(    (?:var|let) editRequest: )"),
     lambda m: m.group(1) + "    @State private var padOverlap = PadLayout.homeIndicatorHeight\n" + m.group(2)),
    (re.compile(r"bottomContentInset: bottomContentInset(,\n *unreadMessageID)"), lambda m: "bottomContentInset: bottomContentInset + padOverlap" + m.group(1)),
    (re.compile(r"(showsLoadingSkeleton: showsLoadingSkeleton,\n *bottomContentInset: bottomContentInset)(\n *\)\))"),
     lambda m: m.group(1) + " + padOverlap" + m.group(2) + "\n        .background { PadHomeIndicatorReader(overlap: $padOverlap) }"),
]

FILE_RULES = {
    "SettingsPageComponents.swift": [
        # Pages with a navigation stack of their own would start with a large title.
        (re.compile(r"([.]navigationTitle\(state[.]catalog[.]page\(page\)[.]title\))"), r"\1.toolbarTitleDisplayMode(.inline)"),
        # The sheet is plain white, where the form's white cards need its own background to show.
        (re.compile(r"\n *[.]scrollContentBackground\([.]hidden\)"), ""),
    ],
    "NativeTimelineMediaViewerTransition.swift": [
        # Every timeline update writes the sources it also reads. Unless equal ones count as
        # unchanged, that write asks for the next update, and an open photo never lets go of the CPU.
        (re.compile(r"struct MediaViewerTransitionSource [{]"), "struct MediaViewerTransitionSource: Equatable {"),
    ],
    "NativeTimelineCanvasMediaOverlays.swift": [
        # The timeline is off the window while a video fills the screen, and must leave it playing.
        (re.compile(r"(func reconcileInlinePlayers\(\) [{].*?for \(key, player\) in inlinePlayers) [{]", re.S), r"\1 where !player.padIsFullScreen {"),
        (re.compile(r"for player in inlinePlayers[.]values [{]\n( *player[.]stop\(\)\n)( *)(player[.]removeFromSuperview\(\)\n)( *[}]\n) *inlinePlayers[.]removeAll\(\)\n"),
         r"for (key, player) in inlinePlayers where !player.padIsFullScreen {\n\1\2\3\2inlinePlayers[key] = nil\n\4"),
    ],
    "NativeTimelineInlinePlayer.swift": [
        (re.compile(r"(    private let playerView = AVPlayerView\(\)\n)"), r"\1    var padIsFullScreen: Bool { playerView.ak_isFullScreen }\n"),
        # Its row can move while the video fills the screen, which the timeline doesn't follow.
        (re.compile(r"(func playerViewDidExitFullScreen\([^\n]*\n[^\n]*\n)( *)layoutPlayer\(\)\n"),
         r"\1\2(superview as? NativeTimelineCanvasView)?.reconcileInlinePlayers()\n\2layoutPlayer()\n"),
        # A UIView's bounds resize it where an NSView's scale it. The controls here also need less room.
        (re.compile(r"controlsLayoutSize = CGSize\(width: 360, height: 240\)"), "controlsLayoutSize = CGSize(width: 320, height: 200)"),
        (re.compile(r"scaler[.]frame = bounds\n( *)scaler[.]bounds[.]size = (CGSize\([^\n]*\))\n"),
         r"scaler.bounds.size = \2\n\1scaler.center = CGPoint(x: bounds.midX, y: bounds.midY)\n\1scaler.transform = CGAffineTransform(scaleX: scale, y: scale)\n"),
    ],
    # A phone stacks the two ways to sign in; macOS holds this window to 860 points.
    "DiscordLoginView.swift": [
        # The keyboard would cover the other ways to sign in before they are seen.
        (re.compile(r"focusedField = [.]identifier\n"), "focusedField = PadLayout.isPhoneSized ? nil : .identifier\n"),
        (re.compile(r"focusedField = identifier[.]isEmpty [?] [.]identifier : [.]password\n"),
         "focusedField = PadLayout.isPhoneSized ? nil : identifier.isEmpty ? .identifier : .password\n"),
        # The device showing the code can't scan it, so a phone offers its Discord app first.
        (re.compile(r"( *)(DiscordQRCodeView\(url: url\)\n)"), r"\1if PadLayout.isPhoneSized { PadDiscordAppSignIn(url: url) }\n\1\2"),
        (re.compile(r'( *)detail\("Open Discord on your phone and scan this code[.]"\)\n'),
         r'\1detail(PadLayout.isPhoneSized ? "Or scan this code with Discord on another device." : "Open Discord on your phone and scan this code.")\n\1if !PadLayout.isPhoneSized { PadDiscordAppSignIn(url: url) }\n'),
        (re.compile(r"[.]textContentType\([.]username\)"), ".textContentType(.username)\n                    .keyboardType(.emailAddress)"),
        (re.compile(r"[.]frame\(minWidth: InterfaceScale[.]metric\(860\), minHeight: InterfaceScale[.]metric\(600\)\)"), ".frame(maxWidth: .infinity, maxHeight: .infinity)"),
        (re.compile(r"HStack\(alignment: [.]center, spacing: InterfaceScale[.]metric\(32\)\) [{]"),
         "let layout = PadLayout.isPhoneSized\n                    ? AnyLayout(VStackLayout(spacing: InterfaceScale.metric(24)))\n                    : AnyLayout(HStackLayout(alignment: .center, spacing: InterfaceScale.metric(32)))\n                layout {"),
        (re.compile(r"[.]frame\(width: InterfaceScale[.]metric\(390\), alignment: [.]leading\)"), ".frame(maxWidth: InterfaceScale.metric(390), alignment: .leading)"),
        (re.compile(r"[.]frame\(width: 1, height: InterfaceScale[.]metric\(300\)\)"), ".frame(width: PadLayout.isPhoneSized ? nil : 1, height: PadLayout.isPhoneSized ? 1 : InterfaceScale.metric(300))"),
        (re.compile(r"[.]padding\([.]horizontal, InterfaceScale[.]metric\(34\)\)"), ".padding(.horizontal, PadLayout.isPhoneSized ? 16 : InterfaceScale.metric(34))"),
    ],
    # The macOS margin would leave a phone's dialogs too little of its width.
    "WindowModalPanel.swift": [
        (re.compile(r"[.]padding\(InterfaceScale[.]metric\(24\)\)"), ".padding(PadLayout.isPhoneSized ? 8 : InterfaceScale.metric(24))"),
        (re.compile(r"(geometry[.]size[.](?:width|height) - )InterfaceScale[.]metric\(48\)"), r"\1(PadLayout.isPhoneSized ? 16 : InterfaceScale.metric(48))"),
    ],
    "InboxPopoverView.swift": [
        # No room for the count.
        (re.compile(r"if unreadCount > 0 [{]"), "if unreadCount > 0, !PadLayout.isPhoneSized {"),
        (re.compile(r"([.]labelsHidden\(\)\n *)[.]fixedSize\(\)"), r"\1.fixedSize(horizontal: !PadLayout.isPhoneSized, vertical: true)"),
    ],
    "AccessibilitySettingsPage.swift": [
        (re.compile(r"GridRow [{]"), "PadGridRow {"),
    ],
    "ImportExportSettingsPage.swift": [
        (re.compile(r"GridRow [{]"), "PadGridRow {"),
    ],
    "KeyboardShortcutsSettingsPage.swift": [
        (re.compile(r"width: InterfaceScale[.]metric\(142\)"), "width: InterfaceScale.metric(PadLayout.isPhoneSized ? 100 : 142)"),
    ],
    "ProfileThemeTile.swift": [
        (re.compile(r"Text\(title, bundle: #bundle\)"), "Text(title, bundle: #bundle)\n                    .lineLimit(1).minimumScaleFactor(0.7)"),
    ],
    "InputBarSettingsSection.swift": [
        (re.compile(r'Text\("Message"\)\n'), 'Text("Message")\n                            .lineLimit(1).minimumScaleFactor(0.7)\n'),
    ],
    "ColorPickerHueRing.swift": [
        (re.compile(r"(static var width: CGFloat [{] )(InterfaceScale[.]metric\(330\))"), r"\1PadLayout.fitWidth(\2, margin: 72)"),
    ],
    "SakuraCordColorPicker.swift": [
        (re.compile(r"[.]padding\(InterfaceScale[.]metric\(24\)\)"), ".padding(PadLayout.isPhoneSized ? 16 : InterfaceScale.metric(24))"),
    ],
    "ProfileDisplayName.swift": [
        # Drawn bottom-up, as in an NSView that is not flipped.
        (re.compile(r"(guard let context = NSGraphicsContext[.]current[?][.]cgContext, let naturalLayout else [{] return [}]\n)"),
         r"\1        context.translateBy(x: 0, y: bounds.height)\n        context.scaleBy(x: 1, y: -1)\n"),
    ],
    "ModalGlassButton.swift": [
        # Two of these and a phone's width leave no room for some labels.
        (re.compile(r"            Label\(label, systemImage: symbol\)\n"),
         "            ViewThatFits(in: .horizontal) {\n                Label(label, systemImage: symbol)\n                Label(label, systemImage: symbol).labelStyle(.iconOnly)\n            }\n"),
    ],
    "ScreenShareWindowOverlay.swift": [
        (re.compile(r"[.]padding\(InterfaceScale[.]metric\(24\)\)"), ".padding(PadLayout.isPhoneSized ? 16 : InterfaceScale.metric(24))"),
        (re.compile(r"[.]padding\(InterfaceScale[.]metric\(36\)\)"), ".padding(PadLayout.isPhoneSized ? 8 : InterfaceScale.metric(36))"),
        # A phone stacks the options and the button that shares.
        (re.compile(r"ZStack [{]\n( *HStack\(spacing: InterfaceScale[.]metric\(10\)\) [{])"),
         r"let layout = PadLayout.isPhoneSized ? AnyLayout(VStackLayout(spacing: InterfaceScale.metric(12))) : AnyLayout(ZStackLayout())\n        layout {\n\1"),
        (re.compile(r"([.]font\([.]interface\([.]callout\)[.]weight\([.]medium\)\)\n)( *)([.]padding\([.]horizontal, )InterfaceScale[.]metric\(14\)"),
         r"\1\2.lineLimit(1).minimumScaleFactor(0.7)\n\2\3PadLayout.isPhoneSized ? 10 : InterfaceScale.metric(14)"),
    ],
    # A tile's name and avatar shrink with it, past reading on a phone.
    "VoiceVideoGrid.swift": [
        (re.compile(r"scale = min\(size[.]width / 640, size[.]height / 360\)"), "scale = max(0.6, min(size.width / 640, size.height / 360))"),
        # The invitation to watch names the screen itself, and its button needs the corner.
        (re.compile(r"""( *)(Label\("\\\(owner[.]name\)'s Screen", systemImage: "display"\)\n.*?[.]padding\(metrics[.]value\(10\)\)\n)""", re.S), r"\1if !showsCenteredWatchAction || !PadLayout.isPhoneSized {\n\1\2\1}\n"),
    ],
    "SakuraCordSessionLoadingView.swift": [
        (re.compile(r"([.]frame\(width: ChatChromeMetrics[.]serverRailWidth\)\n)(    [}]\n\n    private func railItem)"),
         lambda m: m.group(1) + "        .modifier(PadFullHeightRail())\n" + m.group(2)),
        # The real header has neither.
        (re.compile(r"if !isEmbeddedInWorkspace [{] conversationActionSkeleton [}]"), "if !isEmbeddedInWorkspace, !PadLayout.isPhoneSized { conversationActionSkeleton }"),
        (re.compile(r"(            HStack\(spacing: 0\) [{]\n                serverRail\n                channelSidebar\n            [}]\n)"),
         lambda m: m.group(1) + "            .toolbar(removing: PadLayout.isPhoneSized ? .sidebarToggle : nil)\n            .background { if PadLayout.isPhoneSized { PadSidebarButtonRemoval().frame(width: 0, height: 0) } }\n"),
        (re.compile(r"\n *SkeletonShape\(cornerRadius: InterfaceScale[.]metric\(3\)\)\n *[.]frame\(width: InterfaceScale[.]metric\(52\), height: InterfaceScale[.]metric\(7\)\)"), ""),
        (re.compile(r"\n *[.]padding\([.]leading, SidebarAccountControlMetrics[.]contentInset\)"), ""),
        # The member list is closed on a phone.
        (re.compile(r"            InspectorDivider\(\)\n            memberList\n"), "            if !PadLayout.isPhoneSized {\n                InspectorDivider()\n                memberList\n            }\n"),
        (re.compile(r"(@State private var columnVisibility: NavigationSplitViewVisibility = )[.]all"), r"\1PadLayout.isPhoneSized ? .detailOnly : .all"),
        # The sidebar's title.
        (re.compile(r"(SkeletonShape\(cornerRadius: InterfaceScale[.]metric\(4\)\)\n)( *[.]frame\(width: InterfaceScale[.]metric\(132\))"), r"\1                .opacity(PadLayout.isPhoneSized ? 0 : 1)\n\2"),
    ],
    "SakuraCordLoginField.swift": [
        (re.compile(r"textFieldStyle\([.]plain\)"), "textFieldStyle(.plain)\n            .textInputAutocapitalization(.never)\n            .autocorrectionDisabled()"),
    ],
    "JoinServerView.swift": [
        (re.compile(r'TextField\("Invite link or code", text: [$]text\)'), lambda m: m.group(0) + "\n                    .textInputAutocapitalization(.never)\n                    .autocorrectionDisabled()"),
    ],
    "AccountSwitcherView.swift": [
        # Lines the names up with the rows that have a button; a phone needs the width.
        (re.compile(r"[.]frame\(width: InterfaceScale[.]metric\(78\), height: 1\)"), ".frame(width: PadLayout.isPhoneSized ? 0 : InterfaceScale.metric(78), height: 1)"),
        (re.compile(r"[.]frame\(minWidth: InterfaceScale[.]metric\(860\), minHeight: InterfaceScale[.]metric\(600\)\)"), ".frame(maxWidth: .infinity, maxHeight: .infinity)"),
        (re.compile(r"[.]padding\([.]horizontal, InterfaceScale[.]metric\(34\)\)"), ".padding(.horizontal, PadLayout.isPhoneSized ? 16 : InterfaceScale.metric(34))"),
    ],
    "ScheduleMessageDialog.swift": [
        (re.compile(r"[.]frame\(width: 400\)"), ".frame(width: PadLayout.fitWidth(400))"),
    ],
    # arrowEdge means the anchor's edge on macOS but the popover's edge on iOS, where
    # it is also strict: a popover forced toward a window edge collapses. Without it,
    # iPadOS picks a side that fits, as macOS does when the requested side has no room.
    "ServerTagCard.swift": [
        (re.compile(r"[.]popover\(isPresented: [$]isPresented, arrowEdge: [.]bottom\)"), ".popover(isPresented: $isPresented)"),
    ],
    "NativeMemberListViewBridge.swift": [
        (re.compile(r"(final class NativeMemberListScrollView: NSScrollView [{]\n)"), lambda m: m.group(1) + "    override var ak_insetsForBars: Bool { true }\n\n"),
        (re.compile(r"width: max\(0, contentSize[.]width\)"), "width: max(0, nsContentSize.width)"),
    ],
    "StableAnchoredPopover.swift": [
        # Layout often settles while a popover fades out, and that must not bring it back.
        (re.compile(r"(private func refreshPresentation\(\) [{]\n *guard shouldPresent, )popover != nil"), r"\1popover?.ak_isClosing == false"),
        (re.compile(r"    static func constrainedContentSize"), "    @MainActor static func constrainedContentSize"),
        # A phone has too little room beside most buttons. The popover covers its button instead of losing its edges.
        (re.compile(r"(\) -> CGSize [{]\n)(        let available = max\(1, placement[.]availableSpace - sourceClearance\))"),
         r"\1        if PadLayout.isPhoneSized { return contentSize }\n\2"),
        # NSPopover here may cover its anchor to stay on screen; a card squeezed beside it is cut off.
        (re.compile(r"CGSize\(width: min\(contentSize[.]width, available\), height: contentSize[.]height\)"), "contentSize"),
        (re.compile(r"!self[.]isInsidePopover\(event[.]window, popover: popover\)"), "!popover.ak_contains(event)"),
        (re.compile(r"popover[.]contentViewController[?][.]view[.]window[?][.]ignoresMouseEvents =\s*configuration[.]ignoresMouseEvents"),
         "popover.contentViewController?.view.isUserInteractionEnabled = !configuration.ignoresMouseEvents"),
    ],
    "PopoverEscapeKeyCoordinator.swift": [
        (re.compile(r"arrowEdge: arrowEdge\n"), "arrowEdge: nil\n"),
        (re.compile(r"^( +)(content\((?:value)?\))\n( +)[.]background [{]", re.M),
         lambda m: f"{m.group(1)}{m.group(2)}\n{m.group(3)}.fixedSize()\n{m.group(3)}.presentationCompactAdaptation(.popover)\n{m.group(3)}.background {{"),
    ],
    "NativeMemberListCanvasView.swift": [
        # A finger that lands on a member may be about to scroll, so it counts when it lifts.
        (re.compile(r"override func mouseDown\(with event: NSEvent\) [{]\n( *guard )"), r"override func mouseUp(with event: NSEvent) {\n\1!NSEvent.ak_isDrag, "),
        (re.compile(r"override func draw\(_ dirtyRect: NSRect\) [{]"), "func drawCanvas(_ dirtyRect: NSRect) {"),
        (re.compile(r"(    override func updateTrackingAreas\(\) [{])"), lambda m: """    private lazy var viewportBacking: NSViewportBackingView = {
        let backing = NSViewportBackingView(frame: .zero)
        backing.drawContent = { [weak self] rect in self?.drawCanvas(rect) }
        return backing
    }()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        viewportBacking.attach(to: self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        viewportBacking.reposition()
    }

    override func setNeedsDisplay() { viewportBacking.invalidate(nil) }
    override func setNeedsDisplay(_ rect: CGRect) { viewportBacking.invalidate(rect) }

""" + m.group(1)),
    ],
    "DiscordCaptchaPresentation.swift": [
        (re.compile(r"[.]frame\(width: InterfaceScale[.]metric\(520\), height: InterfaceScale[.]metric\(590\)\)"),
         ".frame(width: PadLayout.fitWidth(InterfaceScale.metric(520), margin: 64), height: PadLayout.fitHeight(InterfaceScale.metric(590), margin: 120))"),
        (re.compile(r'webView[.]setValue\(false, forKey: "drawsBackground"\)'), "webView.isOpaque = false; webView.backgroundColor = .clear; webView.scrollView.backgroundColor = .clear"),
    ],
    # iPadOS draws its sidebar toggle where macOS draws the server name; keep the
    # toggle at the sidebar's trailing edge, which is where macOS places it.
    # macOS sets this through a private NSApplication accent.
    "AppAccentColorController.swift": [
        (re.compile(r"        let setter = NSSelectorFromString.*?NSApp[.]perform\(setter, with: color\)\n", re.S),
         """        let color = NSColor(rgb)
        NSColor.ak_accentColor = color
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.tintColor = color }
        }
"""),
        (re.compile(r"guard frameLink == nil,\s*let screen = [^\n]*\n\s*else"), "guard frameLink == nil else"),
        (re.compile(r"screen[.]displayLink\("), "CADisplayLink("),
    ],
    "SettingsView.swift": [
        (re.compile(r"SettingsSidebar\(\n( *)"), r"SettingsSidebar(\n\1model: model,\n\1"),
        # A phone opens on the list, and moves on when something in it is chosen.
        (re.compile(r"(    @State private var columnVisibility: NavigationSplitViewVisibility = [.]all\n)"),
         lambda m: m.group(1) + "    @State private var padColumn: NavigationSplitViewColumn = .sidebar\n    @Environment(\\.dismiss) private var padDismiss\n"),
        (re.compile(r"NavigationSplitView\(columnVisibility: [$]columnVisibility\)"),
         "NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $padColumn)"),
        (re.compile(r"onSearchResultActivated: dismissSearchFocus\n( *)\)"),
         lambda m: "onSearchResultActivated: {\n                    dismissSearchFocus()\n                    padColumn = .detail\n                },\n                padPageChosen: { padColumn = .detail }\n" + m.group(1) + ")\n            .navigationTitle(Text(verbatim: \"Settings\"))\n            .toolbarTitleDisplayMode(.inline)\n            .toolbar { ToolbarItem(placement: .cancellationAction) { if padColumn == .sidebar, PadLayout.isPhoneSized { padCloseButton } } }"),
        (re.compile(r"( *)controlID: request[.]controlID\n( *)\)\n( *// The profile picker)"),
         lambda m: f"{m.group(1)}controlID: request.controlID\n{m.group(2)})\n{m.group(2)}padColumn = .detail\n{m.group(3)}"),
        (re.compile(r"(    private func dismissSearchFocus\(\) [{])"),
         lambda m: """    private var padCloseButton: some View {
        Button("Close", systemImage: "xmark") { padDismiss() }
            .keyboardShortcut("w", modifiers: .command)
    }

""" + m.group(1)),
        # A column's background belongs to its content here; set outside the split view it does nothing.
        (re.compile(r"[.]navigationSplitViewColumnWidth\(min: 190, ideal: 220, max: 280\)"),
         ".containerBackground(.clear, for: .navigation)\n            .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 300)"),
        (re.compile(r"(profileEditor: profileEditor\n            \))(\n        [}]\n        [.]searchable)"),
         lambda m: m.group(1) + "\n            .containerBackground(.clear, for: .navigation)\n            .toolbar { ToolbarItem(placement: .topBarTrailing) { if !PadLayout.isPhoneSized { padCloseButton } } }" + m.group(2)),
        (re.compile(r"minWidth: InterfaceScale[.]windowLength\(1060, axis: [.]horizontal\)"), "minWidth: 0"),
        # macOS sizes its window to this; a sheet has its own width, and the rest was left empty.
        (re.compile(r"maxWidth: InterfaceScale[.]windowLength\(1060, axis: [.]horizontal\)"), "maxWidth: .infinity"),
    ],
    # A compact window shows one column at a time; the overflow button can hold everything.
    "WorkspaceToolbarItems.swift": [
        # Touch targets, as Apple recommends for a finger.
        (re.compile(r"[.]frame\(minHeight: 36\)"), ".frame(minHeight: 44)"),
        (re.compile(r"[.]frame\(minWidth: 36\)"), ".frame(minWidth: 44)"),
        (re.compile(r'Label\("More", systemImage: "chevron[.]right[.]2"\)'), 'Label("More", systemImage: gathersEverything ? "ellipsis" : "chevron.right.2")'),
        (re.compile(r"[.]glassEffect\([.]regular, in: Capsule\(\)\)\n    [}]\n[}]\n\nextension View"),
         ".glassEffect(PadLayout.isPhoneSized ? .identity : .regular, in: Capsule())\n    }\n}\n\nextension View"),
        (re.compile(r"static let iconSize: CGFloat = 17"), "static let iconSize: CGFloat = 21"),
        (re.compile(r"(    var presentsPanels = true\n)"),
         lambda m: m.group(1) + "    var gathersEverything = false\n    var privateChannel: Channel?\n    var thread: MessageThreadSummary?\n"),
        (re.compile(r"        return \[entries\]\n"),
         "        if gathersEverything { entries += padGatheredEntries }\n        return [entries] + (thread.map { ThreadActionsMenu(model: model, thread: $0, surface: .fullView).sections } ?? [])\n"),
        (re.compile(r"(    private var menu: \[\[ActionMenuEntry\]\] [{]\n)"),
         lambda m: """    private func padCall(_ channel: Channel, withVideo: Bool) {
        Task { [model] in
            if model.joinablePrivateCall(in: channel.id) != nil {
                await model.joinPrivateCall(in: channel, withVideo: withVideo)
            } else {
                await model.startPrivateCall(in: channel, withVideo: withVideo)
            }
        }
    }

    private var padGatheredEntries: [ActionMenuEntry] {
        var entries: [ActionMenuEntry] = []
        if PadToolbarSearch.shared.isOffered {
            entries.append(ActionMenuEntry(
                id: "search", title: "Search", systemImage: "magnifyingglass",
                content: .action { [model] in model.messageSearch.isInputFocused = true }
            ))
        }
        if let channel = privateChannel, model.activeVoiceChannel?.id != channel.id {
            entries.append(ActionMenuEntry(
                id: "voice-call", title: "Start Voice Call", systemImage: "phone.fill",
                content: .action { padCall(channel, withVideo: false) }
            ))
            entries.append(ActionMenuEntry(
                id: "video-call", title: "Start Video Call", systemImage: "video.fill",
                content: .action { padCall(channel, withVideo: true) }
            ))
        }
        if PadCatchUp.isAvailable {
            entries.append(ActionMenuEntry(
                id: "catch-up", title: "Catch Me Up", systemImage: "text.line.3.summary",
                content: .action { [model] in PadCatchUp.present(model: model) }
            ))
        }
        entries.append(ActionMenuEntry(
            id: "members", title: "Members", systemImage: "person.2", content: .action(model.toggleMemberInspector)
        ))
        return entries
    }

""" + m.group(1)),
    ],
    "RootView.swift": [
        # The sidebar's own title, where a navigation bar's height is kept free for it.
        (re.compile(r"(updateStatus: [{] await model[.]updateStatus\([$]0\) [}]\n( *)\)\n)( *[}]\n *[.]environment\(\\[.]reducesSidebarMotion)"),
         lambda m: m.group(1) + m.group(2) + ".padding(.top, PadLayout.navigationBarHeight)\n" + m.group(3)),
        (re.compile(r"( *)ServerRailContainer\(model: model, sidebarWidth: sidebarWidth\)\n"), r"\g<0>\1    .modifier(PadFullHeightRail())\n"),
        (re.compile(r"width: toolbarMetrics[.]fieldWidth\n"), "width: max(toolbarMetrics.fieldWidth, min(InterfaceScale.metric(320), PadLayout.windowWidth - 2 * toolbarMetrics.trailingInset))\n"),
        # The Friends page shows these itself (PadFriendsSections).
        (re.compile(r"            if model[.]isMessageRequestsPresented [{]\n *MessageRequestsToolbarTabs.*?FriendsToolbarSections\(model: model\)\n            [}]\n", re.S), "            ToolbarSpacer(.flexible)\n"),
        # Pages without a titlebar of their own use the navigation bar's title.
        (re.compile(r'[.]navigationTitle\(""\)'), '.navigationTitle(usesWorkspaceTitlebar ? "" : conversationToolbarPresentation?.title ?? "")\n            .toolbarTitleDisplayMode(.inline)'),
        # Opaque columns would hide the theme's gradient, leaving only its tinted surfaces.
        (re.compile(r"[.]interfaceScaleRoot\(\)(\n *[.]opacity\(model[.]isSwitchingAccounts [?] 0 : 1\))"),
         lambda m: ".interfaceScaleRoot()\n            .containerBackground(.clear, for: .navigation)" + m.group(1)),
        (re.compile(r'[.]navigationTitle\(usesWorkspaceTitlebar'), lambda m: '.containerBackground(.clear, for: .navigation)\n            ' + m.group(0)),
        (re.compile(r"(    @State private var columnVisibility: NavigationSplitViewVisibility = [.]all\n)"),
         "    // Known from the start, so the launch placeholder already has the phone's layout.\n    @State private var columnVisibility: NavigationSplitViewVisibility = Self.padIsNarrow(PadLayout.windowWidth) ? .detailOnly : .all\n    @State private var padWindowIsNarrow = Self.padIsNarrow(PadLayout.windowWidth)\n    @State private var padWindowWidth = PadLayout.windowWidth\n"),
        (re.compile(r"Task [{] await model[.]navigate\(from: link\) [}]"),
         "Task {\n                await model.navigate(from: link)\n                padCollapseSidebar()\n            }"),
        (re.compile(r"([}] detail: [{]\n)( *Group [{].*?\n *[.])interfaceScaleRoot\(\)(\n( *)[.]onGeometryChange\(for: CGFloat[.]self\) [{] proxy in\n *proxy[.]frame\(in: [.]global\)[.]minX)", re.S),
         lambda m: m.group(1) + m.group(4) + "PadDetailColumnLayout(narrowWidth: padWindowIsNarrow ? padWindowWidth : nil) {\n" + m.group(2) + "interfaceScaleRoot()\n" + m.group(4) + "    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { PadLayout.forModel(model).detailWidthChanged($0, model: model) }\n" + m.group(4) + "}" + m.group(3)),
        (re.compile(r"[.]environment\(\\[.]composerDropInteraction, composerDropInteraction\)"),
         lambda m: ".modifier(PadConversationFollower(model: model, opened: padCollapseSidebar))\n        .background {\n            PadSwipeNavigation(\n                model: model, isEnabled: padWindowIsNarrow, isSidebarOpen: padSidebarCoversConversation,\n                setSidebarOpen: { padSetSidebarOpen($0) }\n            ).frame(width: 0, height: 0)\n        }\n        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { padWindowWidthChanged($0) }\n        // The toolbar slides with the sidebar without laying out, so its field is measured again after.\n        .onChange(of: columnVisibility) { NotificationCenter.default.post(name: UIWindow.ak_safeAreaDidChange, object: nil) }\n        " + m.group(0)),
        (re.compile(r"\s*[.]frame\(\s*minWidth: InterfaceScale[.]windowLength\(860, axis: [.]horizontal\),\s*minHeight: InterfaceScale[.]windowLength\(600, axis: [.]vertical\)\s*\)"), ""),
        (re.compile(r"(                MemberInspectorToolbarButton\(model: model\)\n            [}]\n)(        [}]\n        [.]titlebarButtons\(\))"),
         lambda m: m.group(1) + "            ConversationOverflowToolbarMenu(\n                model: model,\n                pinsChannelID: pinsChannelID,\n                offersThreads: offersThreads,\n                presentsPanels: presentsPanels,\n                gathersEverything: true,\n                privateChannel: selectedPrivateChannel\n            )\n" + m.group(2)),
        (re.compile(r"(private func fullWidthTitlebarActions\([^\n]*-> some View [{]\n)(        HStack\(spacing: ChatChromeMetrics[.]toolbarItemEdgeInset\) [{].*?\n        [}])\n(        [.]titlebarButtons\(\))", re.S),
         lambda m: m.group(1) + "        ViewThatFits(in: .horizontal) {\n            // On a phone they would leave the title only its icon.\n            if !PadLayout.isPhoneSized {\n" + m.group(2) + "\n            }\n            ConversationOverflowToolbarMenu(model: model, pinsChannelID: thread.id, offersThreads: false, presentsPanels: presentsPanels, gathersEverything: true, thread: thread)\n        }\n" + m.group(3)),
        (re.compile(r"[.]navigationSplitViewColumnWidth\(\s*min: ChatChromeMetrics[.]serverRailWidth"),
         lambda m: "// The keyboard belongs to the conversation; the account control stays at the bottom.\n            .ignoresSafeArea(.keyboard, edges: .bottom)\n            .toolbar(removing: .sidebarToggle)\n            .background { PadSidebarButtonRemoval().frame(width: 0, height: 0) }\n            // The bar would take the touches of the servers beside its title, so its one button stands alone.\n            .toolbarVisibility(.hidden, for: .navigationBar)\n            .overlay(alignment: .topLeading) {\n                // Kept inside the sidebar column so it slides off-screen with the sidebar instead of colliding with the detail title.\n                ZStack(alignment: .topLeading) {\n                    if !model.isSwitchingAccounts {\n                        Text(sidebarDisplayName)\n                            .font(.interfaceSystem(\n                                size: InterfaceTypographyMetrics.interfaceTextSize + 2,\n                                weight: .semibold\n                            ))\n                            .lineLimit(1)\n                            .truncationMode(.tail)\n                            .frame(width: InterfaceScale.metric(150), height: InterfaceScale.metric(28), alignment: .leading)\n                            .offset(\n                                x: ChatChromeMetrics.sidebarTitleLeadingOffset,\n                                y: ChatChromeMetrics.sidebarTitleTopOffset(height: InterfaceScale.metric(28))\n                            )\n                    }\n                }\n                .ignoresSafeArea(.container, edges: .vertical)\n                .allowsHitTesting(false)\n            }\n            .overlay(alignment: .topTrailing) {\n                padSidebarToggle\n                    .titlebarButtons()\n                    .padding(.trailing, PadLayout.isPhoneSized ? 16 : 10)\n            }\n            " + m.group(0)),
        # The live sidebar title lives inside the sidebar column overlay above; keep the root overlay only for the account-switch skeleton.
        (re.compile(r"                    [}] else [{]\n                        Text\(sidebarDisplayName\)\n.*?\n                    [}]\n", re.S), "                    }\n"),
        # A phone's sidebar is the whole screen.
        (re.compile(r"min: (ChatChromeMetrics[.]serverRailWidth [+] InterfaceScale[.]metric\(190\)),\s*ideal: (ChatChromeMetrics[.]serverRailWidth [+] InterfaceScale[.]metric\(230\)),\s*max: (ChatChromeMetrics[.]serverRailWidth [+] InterfaceScale[.]metric\(310\))"),
         lambda m: f"min: padSidebarWidth ?? {m.group(1)},\n                ideal: padSidebarWidth ?? {m.group(2)},\n                max: padSidebarWidth ?? {m.group(3)}"),
        (re.compile(r"(showsSearch: model[.]showsWorkspaceMessageSearch [|][|] model[.]showsLocalToolbarSearch)(\n *\))"),
         lambda m: m.group(1) + ",\n                        padIsCovered: padSidebarCoversConversation" + m.group(2)),
        (re.compile(r"[.]toolbar [{]\s*detailToolbar\s*[}]"),
         ".toolbar {\n                detailToolbar\n                ToolbarItem(placement: .topBarLeading) { if columnVisibility == .detailOnly { padSidebarToggle } }\n                    .sharedBackgroundVisibility(PadLayout.isPhoneSized ? .hidden : .automatic)\n                ToolbarItem(id: \"pad-search\") { PadToolbarSearchField(model: model) }\n                    .sharedBackgroundVisibility(PadToolbarSearch.shared.isVisible && PadToolbarSearch.shared.alpha >= 0.5 ? .visible : .hidden)\n            }"),
        (re.compile(r"\n +[.]modifier\(MessageSearchToolbarModifier\(\s*model: model,\s*search: search,\s*prompt: prompt\s*\)\)"), ""),
        # Below the real toolbar row: on iPadOS that row is inside the split view, not above the root.
        (re.compile(r"[.]padding\([.]trailing, toolbarMetrics[.]trailingInset\)"),
         ".onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { PadToolbarSearch.shared.autocompleteFrame = $0 }\n                    .padding(.trailing, toolbarMetrics.trailingInset)\n                    .padding(.top, toolbarMetrics.bottomInset)\n                    .ignoresSafeArea()"),
        (re.compile(r"(    @ViewBuilder private var workspace: some View [{])"),
         lambda m: """    private func padCollapseSidebar() {
        guard padWindowIsNarrow, columnVisibility != .detailOnly else { return }
        padSetSidebarOpen(false)
    }

    private func padSetSidebarOpen(_ isOpen: Bool) {
        withAnimation(model.animates(.sidebar) ? .spring(ChatChromeMetrics.sidebarSpring) : nil) {
            columnVisibility = isOpen ? .all : .detailOnly
        }
    }

    /// A window too narrow for both shows the sidebar on request, over the conversation.
    private func padWindowWidthChanged(_ width: CGFloat) {
        guard width > 0 else { return }
        padWindowWidth = width
        PadLayout.windowWidthChanged(width)
        let isNarrow = Self.padIsNarrow(width)
        guard isNarrow != padWindowIsNarrow else { return }
        padWindowIsNarrow = isNarrow
        columnVisibility = isNarrow ? .detailOnly : .all
    }

    private static func padIsNarrow(_ width: CGFloat) -> Bool {
        PadLayout.windowIsNarrow(width)
    }

    private var padSidebarCoversConversation: Bool { padWindowIsNarrow && columnVisibility != .detailOnly }

    /// The whole window's width where the sidebar and conversation take turns; nil beside it.
    private var padSidebarWidth: CGFloat? { padWindowIsNarrow ? padWindowWidth : nil }

    private var padSidebarToggle: some View {
        Button {
            if padWindowIsNarrow { NSApp.keyWindow?.endEditing(true) }
            padSetSidebarOpen(columnVisibility == .detailOnly)
        } label: {
            if PadLayout.isPhoneSized, columnVisibility == .detailOnly {
                PadHomeTile(model: model)
            } else {
                Label("Toggle Sidebar", systemImage: "sidebar.leading")
            }
        }
    }

""" + m.group(1)),
        # A phone's header is a plain centred title and one button, which holds everything.
        (re.compile(r"TitlebarGlassButtonStyle\(isTitle: true\)"), "TitlebarGlassButtonStyle(hasOwnGlass: !PadLayout.isPhoneSized, isTitle: true)"),
        (re.compile(r"            [}] else [{]\n( *SakuraCordSystemSymbol[.]swiftUIImage\(named: systemImage\))"),
         lambda m: "            } else if !PadLayout.isPhoneSized {\n" + m.group(1)),
        (re.compile(r"size: textSize,\n( *)weight: subtitle == nil [?] [.]regular : [.]semibold"),
         lambda m: f"size: PadLayout.isPhoneSized ? 18 : textSize,\n{m.group(1)}weight: subtitle == nil && !PadLayout.isPhoneSized ? .regular : .semibold"),
        (re.compile(r"(return ViewThatFits\(in: [.]horizontal\) [{]\n)(            HStack.*?\n            [}]\n            HStack.*?\n            [}]\n)(            ConversationOverflowToolbarMenu)", re.S),
         lambda m: m.group(1) + "            if !PadLayout.isPhoneSized {\n" + m.group(2) + "            }\n" + m.group(3)),
    ],
    # The search field is a UITextField, which macOS's check would miss, sending typing to the composer.
    # Quick Look's macOS view does not exist on iPadOS; its controller is the equivalent.
    "MediaViewerFile.swift": [
        (re.compile(r"^import QuickLookUI$", re.M), "import QuickLook"),
        (re.compile(r"private struct MediaViewerQuickLook: NSViewRepresentable [{].*?\n[}]\n", re.S),
         """private struct MediaViewerQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        controller.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in _: QLPreviewController) -> Int { 1 }

        func previewController(_: QLPreviewController, previewItemAt _: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
"""),
    ],
    "DisplayLinkTicker.swift": [
        (re.compile(r"fullRate\(on screen: NSScreen[?]\)"), "fullRate(on screen: UIScreen?)"),
    ],
    # Window coordinates run downward here, and the toolbar is inside the split view.
    "ToolbarObscuredScrollerInset.swift": [
        (re.compile(r"frameInWindow[.]maxY - window[.]contentLayoutRect[.]maxY"), "UIWindow.ak_toolbarBottomY - frameInWindow.minY"),
        (re.compile(r"styleMask[.]contains\([.]fullSizeContentView\) && locationInWindow[.]y > contentLayoutRect[.]maxY"), "locationInWindow.y < UIWindow.ak_toolbarBottomY"),
    ],
    "PrivacySafetySettingsPage.swift": [
        (re.compile(r"(                PrivacyDiscordActivitySection\()"), r"                PadPrivacySection(preferences: model.notificationPreferences)\n\1"),
    ],
    "AccountDevicesSettingsPage.swift": [
        (re.compile(r"(        SettingsForm [{]\n)"), lambda m: m.group(1) + """            Section {
                Button("Scan QR Code…", systemImage: "qrcode.viewfinder") { PadQRSignInSheet.present(model: model) }
            } footer: {
                Text("Log in on a computer by scanning the code on its login page.")
            }
"""),
        (re.compile(r"(struct AccountDevicesSettingsPage: View [{]\n)"), r"\1    let model: AppModel\n"),
    ],
    "MyAccountSettingsPage.swift": [
        (re.compile(r"AccountDevicesSettingsPage\(accountState"), "AccountDevicesSettingsPage(model: model, accountState"),
    ],
    # Links lose their tracking parameters on the way out.
    "AppModelOutgoing.swift": [
        (re.compile(r"(let outgoing = SendMessageDraft\(\s*channelID: channelID,\s*)content: content"), r"\1content: PadLinkCleaner.outgoing(content)"),
    ],
    "AppModelThreads.swift": [
        (re.compile(r"(let draft = SendMessageDraft\(\s*channelID: thread[.]id,\s*)content: content"), r"\1content: PadLinkCleaner.outgoing(content)"),
    ],
    "NativeForumBoardView.swift": [
        (re.compile(r"(    private func updateTopInset\(\) [{]\n        guard let window else [{] return [}]\n)"), lambda m: m.group(1) + "        contentInset.bottom = ak_homeIndicatorOverlap\n"),
        (re.compile(r"\binteractions\b"), "boardInteractions"),
        (re.compile(r"frameInWindow[.]maxY - window[.]contentLayoutRect[.]maxY"), "UIWindow.ak_toolbarBottomY - frameInWindow.minY"),
    ],
    # A UIScrollView is its own clip view, and vertical-only content has no sideways drift to pin.
    "NativeMessageTimelineView.swift": [
        # Rows laid out for a passing width, as while the sidebar closes, would be kept as if made for
        # the settled one, and the conversation would come back with its text off the screen.
        (re.compile(r"( *for index in lowerBound [.][.]< lowerBound [+] count) [{](\n *cacheItemLayout\(items\[index\], layout: layouts\[index\]\))"),
         r"\1 where !previewedRowIdentifiers.contains(items[index].identifier) {\2"),
        # Dragging down into the keyboard takes it along, as in Messages.
        (re.compile(r"( *)(scrollView[.]contentView[.]postsBoundsChangedNotifications = true\n)"), r"\1scrollView.keyboardDismissMode = .interactive\n\1\2"),
        # Turning a phone rewraps rows ahead of an update that changes neither the rows nor
        # the inset, so whether the reader was at the end is what was last reported.
        (re.compile(r"let wasNearBottom = scrollState\(\)[.]isNearBottom\n"),
         "let wasNearBottom = lastReportedState?.isNearBottom ?? scrollState().isNearBottom\n"),
        (re.compile(r"preparation[.]bottomInsetChanged [|][|] \(didMutateItems && !didPrependItems\)"),
         "preparation.bottomInsetChanged || !didPrependItems"),
        (re.compile(r"/// Keeps the timeline's horizontal scroll position at zero[.].*?final class NativeTimelineClipView: NSClipView [{].*?\n[}]\n", re.S), ""),
        (re.compile(r"\n *// The timeline only scrolls vertically, wherever it is placed[.]\n *scrollView[.]contentView = NativeTimelineClipView\(\)"), ""),
    ],
    "FileTypeIconCache.swift": [
        (re.compile(r"NSWorkspace[.]shared[.]icon\(for: type\)[.]draw\(in: (CGRect\(x: 0, y: 0, width: pixels, height: pixels\))\)"),
         lambda m: f"if let icon = AKFileTypeIcon.cgImage(for: type) {{ context.draw(icon, in: {m.group(1)}) }}"),
    ],
    "ForumBoardAccessibility.swift": [
        (re.compile(r"subviews = subviews[.]filter [{] !\([$]0 is ForumBoardAccessibilityProxyView\) [}] [+] ordered"), "for proxy in ordered { addSubview(proxy) }"),
    ],
    "ForumChannelView.swift": [
        (re.compile(r"[.]ignoresSafeArea\([.]container, edges: [.]top\)"), ".ignoresSafeArea(.container, edges: .vertical)"),
        (re.compile(r"geometry[.]containerSize"), "geometry.container__KEEPSize"),
        # The tags get their own row; beside the search field a phone leaves them no width.
        (re.compile(r"/// The forum's search, filter tags.*?(?=private struct ForumBrowseHeader)", re.S), "/// The forum's search, Sort & view and New Post, over its filter tags.\n"),
        (re.compile(r"(    var body: some View [{]\n)(        HStack\(spacing: InterfaceScale[.]metric\(10\)\) [{]\n)(            // A side chat can leave.*?)            // Each forum's tags.*?[.]id\(channel[.]id\)\n(.*?\n        [}]\n)        [.]padding\([.]horizontal, InterfaceScale[.]metric\(14\)\)\n        [.]frame\(height: InterfaceScale[.]metric\(50\)\)\n", re.S),
         lambda m: m.group(1) + "        VStack(spacing: 0) {\n" + m.group(2) + re.sub(r" *// [^\n]*\n", "", m.group(3)).replace("maxWidth: InterfaceScale.metric(220)", "maxWidth: InterfaceScale.metric(360)") + "            Spacer(minLength: 0)\n" + m.group(4) + "            .frame(height: InterfaceScale.metric(50))\n            if !channel.availableTags.isEmpty {\n                ForumTagStrip(model: model, channel: channel).id(channel.id)\n            }\n        }\n        .padding(.horizontal, InterfaceScale.metric(14))\n"),
    ],
    "NativeTimelineCodeCopyControl.swift": [
        (re.compile(r"guard let layer else [{] return [}]"), "guard let layer: CALayer = layer else { return }"),
    ],
    "NativeTimelineCanvasDictionaryLookup.swift": [
        (re.compile(r"override func pressureChange"), "func pressureChange"),
    ],
    # A bitmap context's origin is at the bottom, and UIKit draws text for one at the top.
    "MediaViewer.swift": [
        (re.compile(r"saveToDefaultFolder: [{] save\(item, to: [.]defaultFolder\) [}]"), lambda m: m.group(0) + ",\n            saveToPhotos: item.isPhotoOrVideo ? { save(item, to: .photos) } : nil"),
        # The status bar lies over the window here, and there are no window buttons to clear.
        (re.compile(r"MediaViewerTopChromeMetrics[.](outerPadding|mediaTopInset)"), r"MediaViewerTopChromeMetrics.\1 + PadLayout.windowTopInset"),
        (re.compile(r"(( *)[.]modifier\(\n *MediaViewerStagePresentationEffect\(.*?\n\2\)\n)", re.S),
         lambda m: m.group(1) + m.group(2) + ".modifier(PadMediaSwipe(\n" + m.group(2) + "    interaction: interaction, isImage: item.isImage, move: move, finishDismissal: finishPinchDismissal\n" + m.group(2) + "))\n"),
        (re.compile(r"horizontalInset: 66"), "horizontalInset: PadLayout.isPhoneSized ? 8 : 66"),
        (re.compile(r"[.]padding\([.]leading, InterfaceScale[.]metric\(72\)\)"), ".padding(.leading, InterfaceScale.metric(16))"),
        (re.compile(r"[.]onExitCommand\(perform: close\)"), lambda m: ".modifier(PadMediaArrowKeys(move: move))\n        " + m.group(0)),
    ],
    "ConnectionBrand.swift": [
        (re.compile(r"let resourceURL = Bundle[.]module[.]url\("),
         lambda m: 'let resourceURL = Bundle.module.url(forResource: "pad-\\(resourceName)", withExtension: "png", subdirectory: "ConnectionIconsPNG") ?? Bundle.module.url(forResource: "pad-\\(resourceName)", withExtension: "png") ?? Bundle.module.url('),
    ],
    # A foreground window is often not the one being read on iPadOS, and banners show over it.
    "AppModelNotifications.swift": [
        (re.compile(r"if applicationIsActive [|][|] !notificationPreferences[.]isEnabled [{]"), "if !notificationPreferences.isEnabled {"),
    ],
    "MediaViewerContent.swift": [
        (re.compile(r"@GestureState private var liveMagnification"), "@State private var liveMagnification"),
        (re.compile(r"@GestureState private var liveTranslation"), "@State private var liveTranslation"),
        (re.compile(r"\n *[.]gesture\(\s*MagnifyGesture\(\).*?(\n *[.]accessibilityLabel\(\"Media image\"\))", re.S), lambda m: m.group(1)),
        (re.compile(r"( *)MediaViewerTrackpadPanBridge\(\n"),
         lambda m: """                PadMediaZoomGestures(
                    imageFrame: transformedFrame,
                    isZoomed: effectiveScale > 1,
                    magnifyChanged: { magnification in
                        liveMagnification = magnification
                        guard MediaViewerInteractionModel.isAtMinimumScale(scale), magnification < 1 else {
                            updatePinchDismissal(magnification: 1)
                            return
                        }
                        updatePinchDismissal(magnification: magnification)
                    },
                    magnifyEnded: { magnification in
                        liveMagnification = 1
                        if MediaViewerInteractionModel.isAtMinimumScale(scale), magnification < 1,
                           finishPinchDismissal(magnification) { return }
                        interaction.commitScale(scale * magnification)
                        interaction.commitOffset(MediaViewerLayoutPolicy.clampedOffset(
                            effectiveOffset, scale: scale * magnification,
                            fittedSize: fittedSize, availableSize: availableSize
                        ))
                    },
                    dragChanged: { if effectiveScale > 1 { liveTranslation = $0 } },
                    dragEnded: { translation in
                        liveTranslation = .zero
                        interaction.commitOffset(MediaViewerLayoutPolicy.clampedOffset(
                            CGSize(width: offset.width + translation.width, height: offset.height + translation.height),
                            scale: scale, fittedSize: fittedSize, availableSize: availableSize
                        ))
                    },
                    doubleTapped: interaction.toggleZoom
                )
                .frame(width: availableSize.width, height: availableSize.height)
                .allowsHitTesting(false)

""" + m.group(0)),
    ],
    "NativeEmojiPickerRow.swift": [
        (re.compile(r"(NSGraphicsContext[.]current[?][.]cgContext[.]clear\(CGRect\(x: 0, y: 0, width: cell, height: cell\)\)\n)( *)text[.]draw\(at: CGPoint\(x: \(cell - size[.]width\) / 2, y: \(cell - size[.]height\) / 2 [+] 1\)\)"),
         lambda m: m.group(1) + m.group(2) + "NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: cell)\n" + m.group(2) + "NSGraphicsContext.current?.cgContext.scaleBy(x: 1, y: -1)\n" + m.group(2) + "text.draw(at: CGPoint(x: (cell - size.width) / 2, y: (cell - size.height) / 2 - 1))"),
    ],
    "NativeTimelineCanvasPointerInput.swift": [
        (re.compile(r"NSEvent[.]mouseLocation"), "NSEvent.hoverLocation"),
        # A finger that lands on a reaction may be about to scroll, so it counts when it lifts.
        (re.compile(r"self[.]activateReactionPointerHit\(hit\)\n *return nil\n"), "self.padPressedReaction = hit.target\n            return event\n"),
        (re.compile(r"(matching: [.]leftMouseDown\n *\) [{] \[weak self\] event in\n)"), r"\1            self?.padPressedReaction = nil\n"),
        (re.compile(r"(override func mouseDown\(.*?window[?][.]makeFirstResponder\(self\)\n)", re.S),
         lambda m: m.group(1) + "        if padPressedReaction != nil {\n            pointer.textSelectionGesture = nil\n            setTextSelection(nil)\n            return\n        }\n"),
        (re.compile(r"(    override func mouseUp\(with event: NSEvent\) [{]\n)"),
         lambda m: m.group(1) + "        // A scroll or a swipe took the touch over after it had selected a letter or two.\n        if event.locationInWindow == NSEvent.offScreen, pointer.didDragTextSelection { setTextSelection(nil) }\n        if let pressed = padPressedReaction {\n            padPressedReaction = nil\n            if let hit = reactionPointerHit(at: convert(event.locationInWindow, from: nil)), hit.target == pressed {\n                activateReactionPointerHit(hit)\n            }\n            return\n        }\n"),
        (re.compile(r"(    override func mouseMoved\(with event: NSEvent\) [{]\n)"),
         lambda m: m.group(1) + "        padGIFStar.pointerMoved(to: convert(event.locationInWindow, from: nil))\n"),
        (re.compile(r"(    override func mouseExited\(with event: NSEvent\) [{]\n)"),
         lambda m: m.group(1) + "        padGIFStar.hide()\n"),
    ],
    "NativeTimelineCanvasView.swift": [
        (re.compile(r"(    var actions: NativeTimelineRowActions[?]\n)"), lambda m: m.group(1) + "    let padSwipe = PadTimelineSwipe()\n    var padPressedReaction: NativeTimelineReactionPointerTarget?\n    let padGIFStar = PadGIFFavoriteStar()\n"),
        (re.compile(r"(( *)super[.]init\(frame: frameRect\)\n)"), lambda m: m.group(1) + m.group(2) + "padSwipe.attach(to: self)\n" + m.group(2) + "padGIFStar.attach(to: self)\n"),
        (re.compile(r"mediaViewerHost[.]translatesAutoresizingMaskIntoConstraints = false"), "mediaViewerHost.translatesAutoresizingMaskIntoConstraints = true"),
        (re.compile(r"\n *pressureConfiguration = NSPressureConfiguration\([^\n]*"), ""),
    ],
    # NSLayoutManager's storage is optional on both platforms, unlike UITextView's.
    "ComposerLayoutManager.swift": [
        (re.compile(r"\btextStorage\b"), "textStorage__KEEP"),
    ],
    "ForumPostPreviewTextRenderer.swift": [
        (re.compile(r"let resolved = NSColor\(cgColor: color[.]cgColor\)"), "let resolved = Optional(NSColor(cgColor: color.cgColor))"),
    ],
    "ForumSearchField.swift": [
        (re.compile(r"\bcontrol[.]stringValue = "), "(control as? NSTextField)?.stringValue = "),
    ],
    "DiscordLaunchIcon.swift": [
        (re.compile(r"var transform = AffineTransform\(translationByX: frame[.]minX, byY: frame[.]minY\)\s*transform[.]scale\(scale\)"),
         "let transform = CGAffineTransform(translationX: frame.minX, y: frame.minY).scaledBy(x: scale, y: scale)"),
        (re.compile(r"shape[.]transform\(using: transform\)"), "shape.apply(transform)"),
    ],
    # UIKit's text tables use different edge names and cannot be subclassed to draw,
    # so code blocks and quotes take plain fills and borders in the document viewer.
    "MarkdownDocumentLayout.swift": [
        (re.compile(r"\btextStorage\b"), "textStorage__KEEP"),
        (re.compile(r"[.]absoluteValueType"), ".absolute"),
        (re.compile(r"[.]percentageValueType"), ".percentage"),
        (re.compile(r"[.]fixedLayoutAlgorithm"), ".fixed"),
        (re.compile(r", edge: [.](min|max)([XY])\)"), lambda m: f", rectEdge: .{m.group(1)}{m.group(2)}Edge)"),
        (re.compile(r", edge: edge\)"), ", rectEdge: edge)"),
        (re.compile(r"\[NSRectEdge[.]min([XY]), [.]max([XY])\]"), lambda m: f"[CGRectEdge.min{m.group(1)}Edge, .max{m.group(2)}Edge]"),
        (re.compile(r"setBorderColor\([.]separatorColor, for: [.]minY\)"), "setBorderColor(.separatorColor, rectEdge: .minYEdge)"),
        (re.compile(r"override func drawBackground\(\s*withFrame"), "func drawBackground(\n        withFrame"),
        (re.compile(r"(block[.]setWidth\(px\(8\) [+] 1, type: [.]absolute, for: [.]padding\))"),
         lambda m: m.group(1) + "\n        block.backgroundColor = MarkdownBlockChrome.codeBackgroundColor"),
        (re.compile(r"(block[.]setWidth\(px\(16\), type: [.]absolute, for: [.]padding, rectEdge: [.]minXEdge\))"),
         lambda m: m.group(1) + "\n        block.setWidth(px(4), type: .absolute, for: .border, rectEdge: .minXEdge)\n        block.setBorderColor(.tertiaryLabel, rectEdge: .minXEdge)"),
    ],
    "MarkdownDocumentText.swift": [
        (re.compile(r"textView[.]textStorage[.]flatMap"), "Optional(textView.textStorage).flatMap"),
        (re.compile(r"textView[.]scroll\(NSPoint\("), "textView.enclosingScrollView?.scroll(to: NSPoint("),
    ],
    "NativeTimelineCanvasLinkContextMenu.swift": [
        (re.compile(r"\n *icon[.]size = NSSize\(width: 16, height: 16\)"), ""),
    ],
    # UIView already has `interactions`.
    "ForumBoardPointerInput.swift": [
        # A finger that crossed a card was swiping, not opening it.
        (re.compile(r"(guard )(let hit = hit\(at: point\), hit[.]entry[.]item[.]id == pressedID)"), r"\1!NSEvent.ak_isDrag, \2"),
        (re.compile(r"let isInside = (layoutState)"), r"let isInside = !NSEvent.ak_isDrag && \1"),
        (re.compile(r"\binteractions\b"), "boardInteractions"),
    ],
    "ForumBoardPresentation.swift": [
        (re.compile(r"\binteractions\b"), "boardInteractions"),
    ],
    # macOS hangs these from the window's titlebar; iPadOS has none to reach, so the
    # same items sit over the window's top edge, on the toolbar's row.
    "WorkspaceTitlebar.swift": [
        # A phone centres its title in the window, or as near as the buttons allow.
        (re.compile(r"let titleWidth = fills [?]([^\n]*)\n"),
         lambda m: "let padCenters = PadLayout.isPhoneSized\n        let titleWidth = !padCenters && fills ?" + m.group(1)
         + "\n        // Search takes the whole row.\n        views.title.container.isHidden = padCenters && available < 60"
         + "\n        let titleX = padCenters\n            ? max(inset, min(bounds.midX - views.clip.frame.minX - titleWidth / 2, inset + available - titleWidth)) : inset\n"),
        (re.compile(r"x: inset,\n"), "x: titleX,\n"),
        # Over the window, the items would also show over a sidebar that fills it.
        (re.compile(r"(    let showsSearch: Bool\n)(\n    func makeNSView)"), lambda m: m.group(1) + "    var padIsCovered = false\n" + m.group(2)),
        (re.compile(r"( *)anchor[.]overlay[.]apply\("), lambda m: f"{m.group(1)}anchor.overlay.isHidden = padIsCovered\n{m.group(0)}"),
        # Windows place their own columns; one shared geometry would move every window's toolbar.
        (re.compile(r"\n *WorkspaceColumnsGeometry[.]shared[.]observe\(self\)"), ""),
        (re.compile(r"static let shared = WorkspaceColumnsGeometry\(\)\n"),
         """private static let detached = WorkspaceColumnsGeometry()
    private static let byWindow = NSMapTable<NSWindow, WorkspaceColumnsGeometry>.weakToStrongObjects()

    static func forWindow(_ window: NSWindow?) -> WorkspaceColumnsGeometry {
        guard let window else { return detached }
        if let geometry = byWindow.object(forKey: window) { return geometry }
        let geometry = WorkspaceColumnsGeometry()
        byWindow.setObject(geometry, forKey: window)
        return geometry
    }
"""),
        (re.compile(r"let geometry = WorkspaceColumnsGeometry[.]shared\n"),
         "let geometry = WorkspaceColumnsGeometry.forWindow(window)\n        geometry.observe(self)\n"),
        (re.compile(r"WorkspaceColumnsGeometry[.]shared"), "WorkspaceColumnsGeometry.forWindow(window)"),
        # Items sit in the window's top safe area, and each is centered on the search field's line.
        (re.compile(r"^( *)host[.]sizingOptions = \[\]$", re.M),
         lambda m: f"{m.group(0)}\n{m.group(1)}host.safeAreaRegions = []\n{m.group(1)}host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]"),
        (re.compile(r"^( *)container[.]addSubview\(host[.]view\)$", re.M), lambda m: f"{m.group(0)}\n{m.group(1)}host.view.frame = container.bounds"),
        (re.compile(r"        let proposal = ProposedViewSize\(bounds[.]size\)\n.*?        let ideal = content[.]sizeThatFits\([.]unspecified\)\n", re.S),
         """        let ideal = content.sizeThatFits(.unspecified)
        let proposal = ProposedViewSize(width: bounds.width, height: ideal.height)
        let minX = isTrailing ? bounds.maxX - content.sizeThatFits(proposal).width : bounds.minX
        content.place(at: CGPoint(x: minX, y: bounds.midY), anchor: .leading, proposal: proposal)
"""),
        # Beside a phone's open search field there is room for the title only.
        (re.compile(r"let actionsLimit = max\(0, (width - inset [*] 3 - InterfaceScale[.]metric\(96\))\)"),
         lambda m: f"let actionsLimit = width < InterfaceScale.metric(140) ? 0 : max(0, {m.group(1)})"),
        (re.compile(r"island[.]container[.]isHidden = alpha < 0[.]01"), "island.container.isHidden = alpha < 0.01 || actionsLimit == 0"),
        # Actions that gathered into their overflow menu leave the rest of their width to the title.
        (re.compile(r"    var size = CGSize[.]zero\n"), lambda m: m.group(0) + "    /// The width the content took of the frame it was given.\n    var fittedWidth: CGFloat = .infinity\n"),
        (re.compile(r"guard ideal != measurement[.]size else [{] return [}]\n"),
         "let fitted = isTrailing ? content.sizeThatFits(proposal).width : .infinity\n        guard ideal != measurement.size || fitted != measurement.fittedWidth else { return }\n        measurement.fittedWidth = fitted\n"),
        (re.compile(r"let actionsWidth = min\(views[.]actions[.]size[.]width, actionsLimit\)"), "let actionsWidth = min(views.actions.size.width, actionsLimit, views.actions.measurement.fittedWidth)"),
        # In a narrow workspace a side chat covers the conversation rather than narrowing it.
        (re.compile(r"visibleMaxX = min\(span[.]upperBound, fullWidth[?][.]minX [?][?] [.]infinity\)"),
         lambda m: "let padCover = PadLayout.isNarrow(span.upperBound - span.lowerBound)\n                    ? geometry.columns.lazy.filter { $0.id.hasPrefix(\"side-\") }.map(\\.minX).min() : nil\n                visibleMaxX = min(span.upperBound, fullWidth?.minX ?? .infinity, padCover ?? .infinity)"),
        (re.compile(r"private func fadeSearch\(_ alpha: CGFloat\) [{].*?\n    [}]\n", re.S),
         """private func fadeSearch(_ alpha: CGFloat) {
        if PadToolbarSearch.shared.alpha != alpha { PadToolbarSearch.shared.alpha = alpha }
    }
"""),
        # UIHostingController's view is opaque by default; NSHostingController's is transparent.
        (re.compile(r"^( *)host[.]sizingOptions = \[\]$", re.M), lambda m: f"{m.group(0)}\n{m.group(1)}host.view.backgroundColor = .clear"),
        (re.compile(r"guard let titlebar = window[?][.]standardWindowButton\([.]closeButton\)[?][.]superview else [{].*?titlebar[.]addSubview\(overlay\)\n", re.S),
         "installOverlay()\n"),
        (re.compile(r"(        let overlay = WorkspaceTitlebarView\(\)\n)"),
         lambda m: m.group(1) + """
        func installOverlay() {
            guard let content = window?.contentView else {
                overlay.removeFromSuperview()
                return
            }
            if overlay.superview !== content { content.addSubview(overlay) }
            let frame = CGRect(x: 0, y: 0, width: content.bounds.width, height: UIWindow.ak_toolbarCenterY * 2)
            if overlay.frame != frame { overlay.frame = frame }
            overlay.autoresizingMask = [.width]
        }
"""),
        (re.compile(r"(        )anchor[.]overlay[.]apply\("), lambda m: f"{m.group(1)}anchor.installOverlay()\n{m.group(1)}anchor.overlay.apply("),
        (re.compile(r"\n *// The toolbar re-hosts its search field, in fresh glass, whenever.*?for name in \[NSToolbar[^\n]*[{].*?\n        [}]\n", re.S), "\n"),
        (re.compile(r"    @objc private func toolbarItemsDidChange\(.*?\n    [}]\n", re.S), ""),
        (re.compile(r"private var measuredLeadingControlsMaxX: CGFloat [{].*?\n    [}]\n", re.S),
         "private var measuredLeadingControlsMaxX: CGFloat { (PadLayout.isPhoneSized ? 70 : 120) + PadLayout.windowControlsWidth }\n"),
        (re.compile(r"private var searchItemView: NSView[?] [{].*?\n    [}]\n", re.S), "private var searchItemView: NSView? { nil }\n"),
        (re.compile(r"private var searchFieldMinX: CGFloat[?] [{].*?\n    [}]\n", re.S),
         """private var searchFieldMinX: CGFloat? {
        let metrics = PadToolbarSearch.shared.metrics
        return PadToolbarSearch.shared.isVisible && metrics.isValid ? bounds.maxX - metrics.trailingInset - metrics.fieldWidth : nil
    }
"""),
        (re.compile(r"translatesAutoresizingMaskIntoConstraints = false"), "translatesAutoresizingMaskIntoConstraints = true"),
    ],
    "WindowModalOverlay.swift": [
        # UIKit has no resize(withOldSuperviewSize:) to call when the window turns.
        (re.compile(r"        self[.]frame = frame\n"), "        self.frame = frame\n        autoresizingMask = [.flexibleWidth, .flexibleHeight]\n"),
        (re.compile(r"override func resize\(withOldSuperviewSize"), "func resize(withOldSuperviewSize"),
        # A sheet covers the root view, so what opens over one goes straight on the window.
        (re.compile(r"window[.]contentView[?][.]superview [?][?] window[.]contentView$", re.M),
         "(window.rootViewController?.presentedViewController == nil ? window.contentView?.superview : window) ?? window.contentView"),
    ],
    # iPadOS has no static code API and no way to run a downloaded app.
    "PullRequestBuildRecovery.swift": [
        (re.compile(r"\n *var code: SecStaticCode[?].*?signatureVerificationFailed\(validationStatus\)\n\s*[}]", re.S), ""),
    ],
    "WindowModalCoordinator.swift": [
        # A hosting view can't take focus here, which would leave it with the composer.
        (re.compile(r"^( *)window[.]makeFirstResponder\(host\)$", re.M), r"\g<1>window.firstResponder?.resignFirstResponder()\n\g<1>window.makeFirstResponder(host)"),
        (re.compile(r"\(responder as[?] NSText\)[.]flatMap [{][^\n]*?[}] [?][?] "), ""),
    ],
    # Columns reach under the home indicator; each insets its own content from it.
    "ChatWorkspaceView.swift": [
        (re.compile(r"[.]ignoresSafeArea\([.]container, edges: [.]top\)"), ".ignoresSafeArea(.container, edges: .vertical)"),
    ],
    "MemberInspectorView.swift": [
        (re.compile(r"[.]ignoresSafeArea\([.]container, edges: [.]top\)"), ".ignoresSafeArea(.container, edges: .vertical)"),
    ],
    # Messages run beneath the home indicator, with room for it after the newest one.
    "MessageTimelineView.swift": [
        (re.compile(r"[.]ignoresSafeArea\([.]container, edges: [.]top\)"), ".ignoresSafeArea(.container, edges: .vertical)"),
        *PAD_TIMELINE_INSETS,
    ],
    "ThreadConversationView.swift": PAD_TIMELINE_INSETS,
    "GuildResourceConversationView.swift": [
        (re.compile(r"[.]ignoresSafeArea\([.]container, edges: [.]top\)"), ".ignoresSafeArea(.container, edges: .vertical)"),
        (re.compile(r"bottomContentInset: 24"), "bottomContentInset: 24 + PadLayout.homeIndicatorHeight"),
    ],
    "SideConversationPane.swift": [
        (re.compile(r"[.]ignoresSafeArea\([.]container, edges: [.]top\)"), ".ignoresSafeArea(.container, edges: .vertical)"),
    ],
    # These views are placed by frame; UIKit would otherwise leave them to Auto Layout.
    "WorkspaceColumnsHost.swift": [
        (re.compile(r"WorkspaceColumnsGeometry[.]shared"), "WorkspaceColumnsGeometry.forWindow(window)"),
        # Too narrow to share: columns slide over the conversation and hide it, opaque.
        (re.compile(r"max\(paneWidth, ChatChromeMetrics[.]sideConversationMinimumWidth\)"), "padPaneWidth"),
        (re.compile(r": max\(inspectorWidth, ChatChromeMetrics[.]memberListWidth\)"), ": min(max(inspectorWidth, ChatChromeMetrics.memberListWidth), bounds.width)"),
        (re.compile(r"(    private func width\(of column: WorkspaceColumnsHost[.]Column\) -> CGFloat [{]\n)"),
         lambda m: """    private var padIsNarrow: Bool { PadLayout.isNarrow(bounds.width) }

    private var padPaneWidth: CGFloat {
        padIsNarrow ? bounds.width : max(paneWidth, ChatChromeMetrics.sideConversationMinimumWidth)
    }

""" + m.group(1)),
        (re.compile(r"[?] sideConversationWidth(\n *: trailingCoverage)"), lambda m: "? (padIsNarrow ? 0 : sideConversationWidth)" + m.group(1)),
        (re.compile(r"(private func trailingCoverage\(at time: CFTimeInterval, provisionalStart: CFTimeInterval[?]\) -> CGFloat [{]\n)"),
         lambda m: m.group(1) + "        if padIsNarrow { return 0 }\n"),
        (re.compile(r"covered = sideConversationWidth\n"), "covered = padIsNarrow ? 0 : sideConversationWidth\n"),
        (re.compile(r"trailingEdge = bounds[.]maxX - inspectorCovered\n"), "trailingEdge = bounds.maxX - (padIsNarrow ? 0 : inspectorCovered)\n"),
        (re.compile(r"island[.]column[.]isDeparting [?] covered : shown"), "island.column.isDeparting && !padIsNarrow ? covered : shown"),
        (re.compile(r"(( *)let shown = width [*] island[.]reveal[.]value\(at: time\)\n)"),
         lambda m: m.group(1) + m.group(2) + "island.view.backgroundColor = padIsNarrow ? PadLayout.coverColor(isDark: traitCollection.userInterfaceStyle == .dark) : nil\n"),
        (re.compile(r"return AnyView\(content[.]environment\(\\[.]self, environment\)\)"), r"return AnyView(PadToolbarSafeArea(content: content.environment(\\.self, environment)))"),
        # UIHostingController's view is opaque by default; NSHostingController's is transparent.
        (re.compile(r"^( *)host[.]sizingOptions = \[\]$", re.M), lambda m: f"{m.group(0)}\n{m.group(1)}host.view.backgroundColor = .clear"),
        (re.compile(r"translatesAutoresizingMaskIntoConstraints = false"), "translatesAutoresizingMaskIntoConstraints = true"),
    ],
    "ConversationFooterHost.swift": [
        # UIHostingController's view is opaque by default; NSHostingController's is transparent.
        (re.compile(r"^( *)host[.]sizingOptions = \[\]$", re.M), lambda m: f"{m.group(0)}\n{m.group(1)}host.view.backgroundColor = .clear"),
        (re.compile(r"translatesAutoresizingMaskIntoConstraints = false"), "translatesAutoresizingMaskIntoConstraints = true"),
    ],
    # A rail row's drag would otherwise claim every touch that moves, leaving none to scroll.
    "ServerRailDragging.swift": [
        # These follow the finger that drags a server.
        (re.compile(r"window[.]mouseLocationOutsideOfEventStream"), "NSEvent.hoverLocation"),
        (re.compile(r"DragGesture\(minimumDistance: 6, coordinateSpace: [.]global\)\s*[.]onChanged [{] drag[.]changed\(id, [$]0\) [}]\s*[.]onEnded [{] drag[.]ended\(id, [$]0\) [}]"),
         "PadRailReorderGesture(changed: { drag.changed(id, $0) }, ended: { drag.ended(id, $0) })"),
        (re.compile(r"[.]simultaneousGesture\(\s*PadRailReorderGesture"), ".gesture(\n                PadRailReorderGesture"),
        (re.compile(r"_ value: DragGesture[.]Value"), "_ value: PadRailDragValue"),
    ],
    "ServerRailView.swift": [
        # iPadOS draws the hard edge as a visible box over the window's corner.
        (re.compile(r"[.]scrollEdgeEffectStyle\([.]hard, for: [.]top\)"),
         ".scrollEdgeEffectHidden(true, for: .top)\n        .mask { Rectangle().ignoresSafeArea(.container, edges: .bottom) }"),
        (re.compile(r"[.]onScrollPhaseChange [{] _, phase in\n\s+if drag[.]isScrolling"), lambda m: ".scrollDisabled(drag.draggedID != nil)\n        " + m.group(0)),
    ],
    # UIKit draws text for a top-left origin, which this bitmap context doesn't have.
    "DiscordComponentControls.swift": [
        (re.compile(r"(NSGraphicsContext[.]current = context\n)( *)(NSColor[.]clear[.]setFill\(\)\s*NSRect\(\s*x: 0,\s*y: 0,\s*width: (atlasW|w)idth,\s*height: (atlasHeight|height))"),
         lambda m: f"{m.group(1)}{m.group(2)}context.cgContext.translateBy(x: 0, y: CGFloat({m.group(5)}))\n{m.group(2)}context.cgContext.scaleBy(x: 1, y: -1)\n{m.group(2)}{m.group(3)}"),
    ],
    # A text field's baseline sits apart from the symbol's on iPadOS.
    "PollCreationView.swift": [
        (re.compile(r'HStack\(alignment: [.]firstTextBaseline, spacing: InterfaceScale[.]metric\(11\)\) [{](\s*Image\(systemName: "chart[.]bar[.]xaxis"\))'),
         lambda m: "HStack(alignment: .center, spacing: InterfaceScale.metric(11)) {" + m.group(1)),
    ],
    # A touch can come to rest at the loaded edge without a gesture starting there,
    # which is the only intent macOS looks for, and newer pages then never load.
    "NativeMessageTimelineCoordinatorScrolling.swift": [
        (re.compile(r"(let hasIntent = switch direction [{]\s*case [.]earlier: hasEarlierHistoryScrollIntent\s*case [.]later: )hasLaterHistoryScrollIntent"),
         lambda m: m.group(1) + "initialPositionConversation == parent.conversation"),
    ],
    # Being the key window is too narrow on iPadOS, where a visible app in Stage Manager
    # need not hold key status, and a watched stream would never receive video.
    "AppModelScreenSharing.swift": [
        (re.compile(r"let isEnabled = mainWindowIsActive && intent[.]isEnabled"), "let isEnabled = intent.isEnabled"),
    ],
    # The symbol supplies only its shape; a translucent palette color doesn't reach it reliably.
    # iPadOS has no browser to look up; opening a web URL already goes to the default one.
    "MediaViewerActions.swift": [
        (re.compile(r"static func openInBrowser\(_ url: URL\) [{].*?\n    [}]\n", re.S),
         "static func openInBrowser(_ url: URL) {\n        NSWorkspace.shared.open(url)\n    }\n"),
        (re.compile(r"    case saveAs\n    case defaultFolder\n"), lambda m: m.group(0) + "    case photos\n"),
        (re.compile(r"        guard item[.]canSave else [{] return nil [}]\n"), lambda m: m.group(0) + "        if saveDestination == .photos { return try await PadPhotos.save(item) }\n"),
        (re.compile(r"        case [.]saveAs:\n"), lambda m: "        case .photos:\n            return nil\n" + m.group(0)),
        (re.compile(r"let response = panel[.]runModal\(\)"), "let response = await panel.begin()"),
    ],
    # Fields side by side in a column too narrow for their text go under each other.
    "NativeTimelineEmbedLayout.swift": [
        (re.compile(r"        let rows = fieldRows\(fields\)\n"), """        let rows = fieldRows(fields).flatMap { row -> [[PreparedField]] in
            let columnWidth = (width - spacing * CGFloat(row.count - 1)) / CGFloat(row.count)
            guard row.count > 1, columnWidth < InterfaceScale.metric(160) else { return [row] }
            let widest = row.map { max(idealWidth($0.name), idealWidth($0.value)) }.max() ?? 0
            return widest > columnWidth ? row.map { [$0] } : [row]
        }
"""),
    ],
    # Photos and videos belong in the photo library; the default folder appears once one is chosen.
    "MediaSaveMenu.swift": [
        (re.compile(r"    let saveToDefaultFolder: \(\) -> Void\n"), lambda m: m.group(0) + "    var saveToPhotos: (() -> Void)?\n"),
        (re.compile(r"        menu[.]autoenablesItems = false\n"), lambda m: m.group(0) + """        if let saveToPhotos = actions.saveToPhotos {
            menu.addItem(ContextMenuItemSupport.item("Save to Photos", systemImage: "photo.badge.arrow.down", action: saveToPhotos))
        }
"""),
        (re.compile(r"Save As…"), "Save to Files…"),
        (re.compile(r"        menu[.]addItem\(folderItem\)"), "        if defaultFolderName != nil { menu.addItem(folderItem) }"),
    ],
    "SakuraCordCommands.swift": [
        (re.compile(r"    /// Files natively with the signed-in account.*?\n    [}]\n\n", re.S), ""),
        (re.compile(r'            Button\("Report a Bug…"\).*?trackerURL\)\n            [}]\n', re.S), '            Button("SakuraCord for iPhone and iPad") { PadLinks.openProject() }\n'),
    ],
    # Reports go to the macOS project's tracker, which does not cover this build.
    "AppModelIssueReports.swift": [
        (re.compile(r"        issueReports[.]present\(kind\)\n"), "        PadLinks.openNewIssue()\n"),
    ],
    "AboutSettingsServices.swift": [
        (re.compile(r'"https://github[.]com/SakuraCordApp/SakuraCord"'), '"https://github.com/domainus/sakuracord-ios"'),
    ],
    # A UIControl keeps its touches, so the press arrives as a control event, and the
    # point below the button is a positive y in UIKit's top-left coordinates.
    "MediaViewerMoreMenuButton.swift": [
        (re.compile(r'button[.]toolTip = "More"\n'), lambda m: m.group(0) + "        button.tintColor = .white\n"),
        (re.compile(r"( *)button[.]action = #selector\(Coordinator[.]showMenu\(_:\)\)"),
         r"\g<0>\n\g<1>button.addTarget(context.coordinator, action: #selector(Coordinator.showMenu(_:)), for: .touchUpInside)"),
        (re.compile(r"makeMenu\(\)[.]popUp\(\s*positioning: nil,\s*at: NSPoint\(x: 0, y: -4\),\s*in: sender\s*\)"),
         "let anchor: NSView = sender.window?.contentView ?? sender\n            makeMenu().popUp(positioning: nil, at: sender.convert(NSPoint(x: 0, y: sender.bounds.maxY + 4), to: anchor), in: anchor)"),
        (re.compile(r"    override func mouseDown\(with event: NSEvent\) [{].*?\n    [}]\n\n    override func rightMouseDown\(with event: NSEvent\) [{] mouseDown\(with: event\) [}]\n", re.S), ""),
    ],
    "SoftwareUpdatesSettingsPage.swift": [
        (re.compile(r"                Section [{]\n *if let buildID = updateController[.]installedPullRequestBuildID.*?(?=            [}]\n            [.]navigationDestination)", re.S), ""),
        (re.compile(r"(SettingsPageForm\(page: [.]softwareUpdates, state: state\) [{]\n)"),
         lambda m: m.group(1) + """                Section {
                    Label {
                        VStack(alignment: .leading, spacing: InterfaceScale.metric(4)) {
                            Text(verbatim: "SakuraCord doesn't update itself on iPhone and iPad")
                                .font(.interface(.headline))
                            Text(verbatim: "New versions arrive through the app you installed SakuraCord with, such as AltStore, SideStore, Feather or FlareStore.")
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                    }
                    Link(destination: URL(string: "https://domainus.github.io/sakuracord-ios/")!) {
                        Text(verbatim: "Open Install Page")
                    }
                }

"""),
    ],
    "ComposerTextView.swift": [
        (re.compile(r"(( *)let textView = ComposerNSTextView\(frame: [.]zero, textContainer: textContainer\)\n)"),
         lambda m: m.group(1) + m.group(2) + "textView.textDropDelegate = PadComposerDrops.refusing\n"),
        # UIKit returns focus to the composer when a menu closes, even with a modal open over it.
        (re.compile(r"(final class ComposerNSTextView: ComposerAttachmentPasteTextView, WindowModalEscapeConsumer [{]\n)"),
         r"\g<1>    override var canBecomeFirstResponder: Bool {\n        WindowModalCoordinator.allowsInput(for: self) && super.canBecomeFirstResponder\n    }\n\n"),
        (re.compile(r"layoutManager[.]usedRect\(for: textContainer\)[.]maxY"), "textView.ak_fittingTextHeight(width: proposedWidth)"),
        (re.compile(r"private func readAttachments\(from pasteboard: NSPasteboard\) -> Bool [{].*?\n    [}]\n", re.S),
         """private func readAttachments(from _: NSPasteboard) -> Bool {
        guard receivesAttachments, let onReceiveAttachments else { return false }
        let providers = PadPasteboardAttachments.providers()
        guard !providers.isEmpty else { return false }
        PadPasteboardAttachments.receive(providers) { batch in
            if !onReceiveAttachments(.owned(batch), false) { batch.discard() }
        }
        return true
    }

    override func paste(_ sender: Any?) {
        if !readAttachments(from: .general) { super.paste(sender) }
    }
"""),
    ],
    "InterfaceScale.swift": [
        # Read at arm's length on a tablet: 100% in Settings is a little larger than on macOS.
        (re.compile(r"(registrar[.]access\(self, keyPath: \\[.]factor\)\n( *))return storage[.]withLock [{] [$]0 [}]"),
         lambda m: m.group(1) + "return (storage.withLock { $0 } * 1.1 * 100).rounded() / 100"),
        (re.compile(r"let isDefault = InterfaceScale[.]factor == 1 [|][|] isNested"), "let isDefault = isNested"),
        (re.compile(r"if !isDefault [{] size = InterfaceScale[.]controlSize\(size\) [}]"), "if !isDefault { size = InterfaceScale.controlSize(size == .regular ? .small : size) }"),
        (re.compile(r"guard InterfaceScale[.]factor != 1 else [{]\s*return [.]system\(style, design: design, weight: weight\)\s*[}]\s*"), ""),
    ],
    "ChatChromeMetrics.swift": [
        (re.compile(r"static let toolbarIconButtonWidth: CGFloat = 37"), "static let toolbarIconButtonWidth: CGFloat = 44"),
        (re.compile(r"static let sidebarTitleCenterY: CGFloat = 25"), "static var sidebarTitleCenterY: CGFloat { UIWindow.ak_toolbarCenterY }"),
        # A phone is narrower than the pickers.
        (re.compile(r"static var emojiPickerWidth: CGFloat [{] (InterfaceScale[.]metric\(520\)) [}]"), r"@MainActor static var emojiPickerWidth: CGFloat { min(\1, PadLayout.windowWidth - 16) }"),
    ],
    "SakuraCordSignInExperience.swift": [
        (re.compile(r"Rectangle\(\)\s*[.]fill\(colorScheme == [.]dark [?] Color\(hex: 0x101018\) : Color\(hex: 0xF6F5FA\)\)\s*[.]colorEffect\(ShaderLibrary[.]bundle\([.]module\)[.]sakuraSignInLight\(.*?\)\)\n", re.S),
         """MetalShaderSurface(
                function: "sakuraSignInLight",
                elapsed: elapsed,
                colors: [colors[0], colors[colors.count / 2], colors[colors.count - 1]],
                scalar: colorScheme == .dark ? 1 : 0,
                base: colorScheme == .dark ? Color(hex: 0x101018) : Color(hex: 0xF6F5FA)
            )
"""),
    ],
    "SakuraCordAuthenticationComponents.swift": [
        (re.compile(r"static var cardInset: CGFloat [{] InterfaceScale[.]metric\(36\) [}]"), "static var cardInset: CGFloat { InterfaceScale.metric(PadLayout.isPhoneSized ? 20 : 36) }"),
        (re.compile(r"Rectangle\(\)\s*[.]fill\([.]white\)\s*[.]colorEffect\(ShaderLibrary[.]bundle\([.]module\)[.]sakuraAuthenticationLoading\(.*?\)\)\n", re.S),
         """MetalShaderSurface(
                            function: "sakuraAuthenticationLoading",
                            elapsed: elapsed,
                            colors: [colors[0], colors[colors.count - 1]],
                            scalar: intensity
                        )
"""),
    ],
    "SakuraCordWelcomeMetalView.swift": [
        (re.compile(r"try device[.]makeDefaultLibrary\(bundle: [.]module\)"), "try device.makeLibrary(source: SakuraMetalSources.welcomePetals, options: nil)"),
    ],
    "SettingsCatalog+MyAccount.swift": [
        (re.compile(r'"devices", "logins"'), '"devices", "logins", "scan QR code"'),
    ],
    "SettingsSidebar.swift": [
        # The list is where Discord's own app has it.
        (re.compile(r"(filter [{] [$]0[.]id != [.]myAccount [}]\) [{] page in\n.*?\n                    [}]\n)", re.S),
         lambda m: m.group(1) + """                    Button { PadQRSignInSheet.present(model: model) } label: {
                        Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                            .labelStyle(SettingsSidebarLabelStyle(isSelected: false))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
"""),
        (re.compile(r"(struct SettingsSidebar: View [{]\n)"), r"\1    let model: AppModel\n"),
        # On a phone this list is a page of its own, on the same white sheet.
        (re.compile(r"[.]scrollContentBackground\([.]hidden\)"), ".scrollContentBackground(PadLayout.isPhoneSized ? .visible : .hidden)"),
        # A phone shows the list without the page, so no row is the current one.
        (re.compile(r"isSelected [?] Color[.]primary : SakuraCordAccentColor"), "isSelected && !PadLayout.isPhoneSized ? Color.primary : SakuraCordAccentColor"),
        (re.compile(r"List\(selection: [$]selection\) [{]"), "List(selection: Binding<SettingsPageID?>(get: { PadLayout.isPhoneSized ? nil : selection }, set: { if let value = $0 { selection = value; padPageChosen() } })) {"),
        (re.compile(r"(    let onSearchResultActivated: \(\) -> Void\n)(    @State private var selection)"),
         lambda m: m.group(1) + "    let padPageChosen: () -> Void\n" + m.group(2)),
    ],
    "NativeTimelineSendTransition.swift": [
        (re.compile(r"((?:[lL]ayer|Canvas[.]layer)[?]?[.]contents = )(?!nil)([^\n]+)"), lambda m: f"{m.group(1)}nsLayerContents({m.group(2)})"),
        (re.compile(r"let root = CALayer\(\)"), "let root = layer"),
        (re.compile(r"^\s*layer = root\n", re.M), ""),
    ],
    "NativeTimelineReactionTransition.swift": [
        (re.compile(r"^\s*layer = CALayer\(\)\n", re.M), ""),
    ],
    "NativeTimelineTextSpoilerGeometry.swift": [
        (re.compile(r"= view[.](textStorage|layoutManager|textContainer)(?=[, ])"), lambda m: f"= Optional(view.{m.group(1)})"),
    ],
    "SelectableMessageTextView.swift": [
        (re.compile(r"[$]0[.]rangeValue"), "$0"),
        (re.compile(r"textContainer[?][.](maximumNumberOfLines|lineBreakMode)"), lambda m: f"textContainer__KEEP?.{m.group(1)}"),
    ],
    "GIFPickerNativeGrid.swift": [
        # Set on hover only; a layer's border starts out black.
        (re.compile(r"(        layer[?]?[.]borderWidth = )1(\n        addSubview)"), r"\g<1>0\2"),
        (re.compile(r"max\(contentSize[.](width|height), layoutSize"), lambda m: f"max(nsContentSize.{m.group(1)}, layoutSize"),
        (re.compile(r"((?:[lL]ayer|Canvas[.]layer)[?]?[.]contents = )(?!nil)([^\n]+)"), lambda m: f"{m.group(1)}nsLayerContents({m.group(2)})"),
    ],
    "StaticRemoteImage.swift": [
        (re.compile(r"var contentMode: ContentMode = [.]fit [{]"), "var nsContentMode: ContentMode = .fit {"),
        (re.compile(r"view[.]contentMode = contentMode"), "view.nsContentMode = contentMode"),
        (re.compile(r"^( +)contentMode == [.]fill [?]", re.M), lambda m: f"{m.group(1)}nsContentMode == .fill ?"),
    ],
    "ComposerView.swift": [
        (re.compile(r"(await clearFocusOfReusedPane\(\)\n *)isFocused = true"), r"\g<1>if PadHardwareKeyboard.focusesFields { isFocused = true }"),
        # A picker takes the on-screen keyboard's place.
        (re.compile(r"([.]onChange\(of: show(?:Emoji|GIF|Sticker)Picker\) [{] wasPresented, isPresented in\n)"),
         r"\1            if isPresented, !PadHardwareKeyboard.focusesFields { isFocused = false }\n"),
    ],
    "EmojiPickerView.swift": [
        # The on-screen keyboard would cover half the emoji.
        (re.compile(r"searchIsFocused = true"), "searchIsFocused = PadHardwareKeyboard.focusesFields"),
        (re.compile(r"static let columns = 9"), "@MainActor static var columns: Int { max(5, Int(9 * ChatChromeMetrics.emojiPickerWidth / InterfaceScale.metric(520))) }"),
        (re.compile(r"static let itemsPerRow = EmojiPickerGridMetrics[.]columns"), "@MainActor static var itemsPerRow: Int { EmojiPickerGridMetrics.columns }"),
        PICKER_FRAME,
    ],
    # The chat would hide the call in a window with room for only one of them.
    "AppModelSideConversations.swift": [
        (re.compile(r"if selectedChannel[?][.]kind == [.]voice, let selectedChannelID [{]"), "if selectedChannel?.kind == .voice, PadLayout.windowWidth > 1100, let selectedChannelID {"),
    ],
    # Where even the untitled buttons don't fit, they scroll and Leave stays in reach.
    "VoiceControlBar.swift": [
        # Glass is drawn by its container, which has to be inside the scroll view to be clipped by it.
        (re.compile(r"GlassEffectContainer\(spacing: InterfaceScale[.]metric\(8\)\) [{]\n\s*ViewThatFits\(in: [.]horizontal\) [{].*?\n            [}]\n        [}]", re.S),
         """ViewThatFits(in: .horizontal) {
            ForEach([true, false], id: \\.self) { showsTitles in
                GlassEffectContainer(spacing: InterfaceScale.metric(8)) { controlRow(showsTitles: showsTitles) }
                    .fixedSize(horizontal: true, vertical: false)
            }
            HStack(spacing: InterfaceScale.metric(8)) {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: InterfaceScale.metric(8)) { controlRow(showsTitles: false, showsLeave: false) }
                }
                .clipShape(Capsule())
                CallDockLeaveButton(showsTitle: false) { Task { await model.leaveVoice() } }
            }
            .padding(.horizontal, PadLayout.isPhoneSized ? 0 : InterfaceScale.metric(12))
        }"""),
        (re.compile(r"func controlRow\(showsTitles: Bool\)"), "func controlRow(showsTitles: Bool, showsLeave: Bool = true)"),
        (re.compile(r"(CallDockLeaveButton\(showsTitle: showsTitles\) [{]\n.*?\n +[}])", re.S), r"if showsLeave { \1 }"),
        # Tight enough for every button to show on a phone.
        (re.compile(r": InterfaceScale[.]metric\((13|14)\)\)(\n *[.](?:frame|padding)\()"), r": InterfaceScale.metric(PadLayout.isPhoneSized ? 9 : \1))\2"),
    ],
    "GIFPickerView.swift": [
        PICKER_FRAME,
        (re.compile(r"(?<=\n)( +)isFocused = true\n"), r"\1if PadHardwareKeyboard.focusesFields { isFocused = true }\n"),
    ],
    "SoundboardPickerView.swift": [PICKER_FRAME],
    "StickerPickerView.swift": [
        (re.compile(r"static let columns = 3"), "@MainActor static var columns: Int { PadLayout.windowWidth < InterfaceScale.metric(536) ? 2 : 3 }"),
        (re.compile(r"static var cellWidth: CGFloat [{] (InterfaceScale[.]metric\(140\)) [}]"), r"@MainActor static var cellWidth: CGFloat { min(\1, (PadLayout.windowWidth - 100) / 2) }"),
        PICKER_FRAME,
    ],
    "PickerSearchHeader.swift": [
        (re.compile(r"guard !didAutofocus else [{] return [}]"), "guard !didAutofocus, PadHardwareKeyboard.focusesFields else { return }"),
        (re.compile(r"(focusRequestIsScheduled = true\s*)Task [{] @MainActor \[weak self\] in"), lambda m: f"{m.group(1)}Task<Void, Never> {{ @MainActor [weak self] in"),
    ],
    "NativeTimelineMessageMenu.swift": [
        (re.compile(r"(        appendApplicationCommandMenu\(to: menu, row: row, targetsAuthor: targetsAuthor\)\n)(        return menu\n    [}]\n)"),
         lambda m: m.group(1) + "        appendPadActions(to: menu, message: row.message, index: index)\n" + m.group(2) + """
    private func appendPadActions(to menu: NSMenu, message: Message, index: Int) {
        guard message.outboxState == .confirmed, !message.content.isEmpty else { return }
        let copy = menu.items.firstIndex { $0.title == "Copy Text" }.map { $0 + 1 } ?? menu.items.count
        menu.insertItem(actionItem("Select Text…", systemImage: "selection.pin.in.out") {
            PadSheets.present(detents: [.medium(), .large()]) { PadSelectTextSheet(text: message.padReadableText) }
        }, at: copy)
        guard messageInteractionContext == .conversation, PadCatchUp.isAvailable else { return }
        menu.insertItem(actionItem("Summarize Below", systemImage: "text.line.3.summary") { [weak self] in
            guard let self, let start = items.firstIndex(where: { if case let .message(row, _, _) = $0 { row.message.id == message.id } else { false } })
            else { return }
            PadCatchUp.present(items[start...].compactMap { if case let .message(row, _, _) = $0 { row.message } else { nil } })
        }, at: copy + 1)
    }
"""),
        (re.compile(r"(self[?][.]saveMedia\(item, to: [.]defaultFolder\)\n                [}])"),
         lambda m: m.group(1) + ",\n                saveToPhotos: item.isPhotoOrVideo ? { [weak self] in self?.saveMedia(item, to: .photos) } : nil"),
        (re.compile(r"(    override func menu\(for event: NSEvent\) -> NSMenu[?] [{])"), lambda m: """    override func contextMenuPreview(at point: CGPoint) -> UIView? {
        guard let index = rowIndex(at: point.y), layouts.indices.contains(index),
              case .message = items[index]
        else { return nil }
        let item = items[index]
        let frame = rowFrame(at: index)
        let preview = UIImageView(image: bitmap(
            for: item, at: index, layout: layouts[index], width: frame.width,
            preparedMediaKeys: mediaKeys(for: item, at: index)
        ))
        preview.frame = frame
        return preview
    }

""" + m.group(1)),
    ],
    "NativeTimelineReactionInteraction.swift": [
        (re.compile(r"guard let hit,\n(\s+)let reaction = hit[.]reaction,"), lambda m: f"guard isFrontmostAtPointer,\n{m.group(1)}let hit,\n{m.group(1)}let reaction = hit.reaction,"),
    ],
    "SystemSymbolImageCache.swift": [
        (re.compile(r"paletteColors:\s*\[resolvedColor\]"), "paletteColors: [resolvedColor.withAlphaComponent(1)]"),
        (re.compile(r"(from image: NSImage,\s*scale: CGFloat,\s*appearance: NSAppearance)(\s*\) -> NSImage[?])"), r"\g<1>,\n        resolvedColor: NSColor\g<2>"),
        (re.compile(r"(from: configuredImage,\s*scale: CGFloat\(scaleQuarter\) / 4,\s*appearance: appearance)(\s*\))"), r"\g<1>,\n            resolvedColor: resolvedColor\g<2>"),
        (re.compile(r"(hints: \[[.]interpolation: NSImageInterpolation[.]high\]\s*\)\n)( *)graphics[.]flushGraphics\(\)"), r"\g<1>\g<2>resolvedColor.setFill()\n\g<2>UIRectFillUsingBlendMode(CGRect(origin: .zero, size: size), .sourceIn)\n\g<2>graphics.flushGraphics()"),
    ],
    "NativeTimelineRowPainterComponents.swift": [
        (re.compile(r"systemSymbol\(\s*SakuraCordSystemSymbol[.]emojiFaceGrinning,\s*in: MessageReactionMetrics[.]addControlIconFrame\(in: frame\),\s*color: NSColor[.]labelColor[.]withAlphaComponent\(0[.]8\),\s*inset: 0,\s*weight: [.]medium\s*\)"),
         "PadCenteredSymbol.draw(SakuraCordSystemSymbol.emojiFaceGrinning, in: frame, visibleHeight: InterfaceScale.metric(15), color: NSColor.labelColor.withAlphaComponent(0.8))"),
    ],
    # Rows are always drawn into sRGB bitmaps here, hovered or not, so none needs the window's space.
    "NativeTimelineCanvasDrawing.swift": [
        (re.compile(r"[?][.]retagging\(with: window[?][.]colorSpace [?][?] [.]sRGB\)"), ""),
    ],
    # Choosing a row leaves a sidebar that fills the window, also when the row is already selected.
    # The avatar stands out of a slimmer-looking bar that holds only the name and a plain gear.
    "AccountControlView.swift": [
        (re.compile(r"(                    accountActivated: [{]\n *isYouPopoverPresented = false\n *[}]\n)( *\)\n *[}]\)\n)"),
         lambda m: m.group(1).rstrip("\n") + """,
                    scanCode: {
                        isYouPopoverPresented = false
                        Task {
                            // The sheet can't open from a popover that is closing.
                            try? await Task.sleep(for: .milliseconds(500))
                            PadQRSignInSheet.present(model: model)
                        }
                    }
""" + m.group(2)),
        (re.compile(r"(    let accountActivated: \(\) -> Void\n)(\n    @State private var isStatusPopoverPresented)"), r"\1    let scanCode: () -> Void\n\2"),
        (re.compile(r"(                    accountActivated: accountActivated\n *\)\n            [}]\n)"),
         lambda m: m.group(1) + """
            Button(action: scanCode) {
                HStack(spacing: InterfaceScale.metric(10)) {
                    Image(systemName: "qrcode.viewfinder").frame(width: InterfaceScale.metric(18))
                    Text("Scan QR Code")
                    Spacer()
                }
                .frame(height: InterfaceScale.metric(38))
                .padding(.horizontal, InterfaceScale.metric(8))
                .contentShape(.rect)
            }
            .buttonStyle(PopoverRowButtonStyle())
"""),
        # A glass container draws its glass over everything else in it, the avatar included.
        (re.compile(r"GlassEffectContainer\(spacing: SidebarAccountControlMetrics[.]surfaceSpacing\) [{]"), "Group {"),
        (re.compile(r"static var avatarSize: CGFloat [{] InterfaceScale[.]metric\(32\) [}]"), "static var avatarSize: CGFloat { InterfaceScale.metric(60) }"),
        (re.compile(r"static var settingsIconSize: CGFloat [{] InterfaceScale[.]metric\(14\) [}]"), "static var settingsIconSize: CGFloat { InterfaceScale.metric(20) }"),
        (re.compile(r"static var settingsDiameter: CGFloat [{] InterfaceScale[.]metric\(30\) [}]"), "static var settingsDiameter: CGFloat { InterfaceScale.metric(44) }"),
        (re.compile(r"HStack\(spacing: InterfaceScale[.]metric\(8\)\) [{]\n *accountAvatar\n\n *VStack.*?\n                    [}]\n", re.S),
         """HStack(spacing: InterfaceScale.metric(12)) {
                    Color.clear.frame(width: SidebarAccountControlMetrics.avatarSize, height: 1)
                    Text(displayName)
                        .font(.interfaceSystem(size: InterfaceScale.metric(19), weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
"""),
        (re.compile(r"\n *[.]padding\([.]leading, SidebarAccountControlMetrics[.]contentInset\)"), ""),
        (re.compile(r"[.]buttonStyle\([.]plain\)(\n *[.]onModalHover [{] isMainHovering)"),
         lambda m: '.buttonStyle(.plain)\n            .accessibilityLabel("\\(displayName), \\(subtitle)")' + m.group(1)),
        (re.compile(r"ComposerActionButton\(\n *icon: Image\(systemName: \"gearshape[.]fill\"\).*?\n            \)\n", re.S),
         """Button { openSettings() } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: SidebarAccountControlMetrics.settingsIconSize))
                    .frame(width: SidebarAccountControlMetrics.settingsDiameter, height: SidebarAccountControlMetrics.settingsDiameter)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isSettingsHovering = $0 }
"""),
        (re.compile(r"([.]glassEffect\([.]regular, in: shape\)\n)(        [.]animation)"),
         lambda m: m.group(1) + """        .overlay(alignment: .leading) {
            accountAvatar.allowsHitTesting(false).accessibilityHidden(true)
        }
        .padding(.top, (SidebarAccountControlMetrics.avatarSize - height) / 2)
""" + m.group(2)),
        (re.compile(r"indicatorSize: InterfaceScale[.]metric\(10\)"), "indicatorSize: InterfaceScale.metric(16)"),
    ],
    "ChannelSidebarView.swift": [
        # Colours resolved for the unread dots don't follow the device into dark mode,
        # and glass dims .primary, so the dots take the system's own label colour.
        (re.compile(r"    // Resolve in the row[^\n]*\n    let color: Color[.]Resolved"), "    let color: Color"),
        (re.compile(r"channelForegroundStyle[.]resolve\(in: environment\)"), "Color(uiColor: .label).opacity(isMuted && !isSelected ? 0.32 : 1)"),
        (re.compile(r"nameForegroundStyle[.]resolve\(in: environment\)"), "Color(uiColor: .label).opacity(row.isMuted && !isSelected ? 0.35 : 1)"),
        (re.compile(r"[.]fill\(Color\(row[.]color\)\)"), ".fill(row.color)"),
        # The list runs beneath the home indicator; the account control stays above it.
        (re.compile(r"(@State private var accountControlHeight: CGFloat = 0\n)"), lambda m: m.group(1) + "    @State private var bottomSafeArea: CGFloat = 0\n"),
        (re.compile(r"[.]frame\(maxWidth: [.]infinity\)(\n *)([.]onGeometryChange\(for: CGFloat[.]self\))"),
         lambda m: f".frame(maxWidth: .infinity){m.group(1)}.padding(.bottom, bottomSafeArea){m.group(1)}{m.group(2)}"),
        (re.compile(r"([.]allowsHitTesting\(false\)\n        [}]\n)(    [}]\n\n    @ViewBuilder private var conversationList)"),
         lambda m: m.group(1) + "        .ignoresSafeArea(.container, edges: .bottom)\n        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomSafeArea = $0 }\n" + m.group(2)),
        (re.compile(r"(set: [{] newSelection in\n)( *)(guard guildSelection|switch newSelection [{]\n *case [.]friends)"),
         lambda m: f"{m.group(1)}{m.group(2)}if newSelection != nil {{ PadLayout.forModel(voiceModel).destinationsChosen += 1 }}\n{m.group(2)}{m.group(3)}"),
    ],
    # A UIImage has no drawing cache to turn off.
    "MentionAttachmentRenderer.swift": [
        (re.compile(r"\n *image[.]cacheMode = [.]never"), ""),
    ],
    # PadToolbarSearch.swift supplies the field, its metrics and its controller.
    "ToolbarSearchFieldController.swift": [
        (re.compile(r"\A.*?(?=/// What the toolbar search field edits)", re.S), "import SakuraCordModels\nimport SwiftUI\n\n"),
    ],
    # The composer's typing monitor must leave UIKit's own text fields alone.
    "ComposerUnfocusedTypingMonitor.swift": [
        (re.compile(r"guard let view = responder as[?] NSView else [{] return false [}]"),
         "if responder is UITextField { return true }\n        guard let view = responder as? NSView else { return false }"),
    ],
    # PadSettings lists what only a Mac has; its controls go from their pages here too.
    "SettingsCatalog.swift": [
        (re.compile(r"pages: SettingsCatalog[.]foundationPages,\n( *)controls: SettingsCatalog[.]foundationControls"),
         lambda m: "pages: SettingsCatalog.foundationPages.filter { !PadSettings.hiddenPages.contains($0.id) },\n" + m.group(1) + "controls: SettingsCatalog.foundationControls.filter(PadSettings.offers)"),
    ],
    "GeneralSettingsPage.swift": [
        (re.compile(r"            Section [{]\n *Toggle\(\"Confirm quitting.*?header: [{].*?\n            [}]\n", re.S), ""),
        (re.compile(r"            Toggle\(\n *\"Open at login\".*?(?=            Picker\(\"Launch destination\")", re.S), ""),
    ],
    "AppearanceSettingsPage.swift": [
        (re.compile(r"                LabeledContent\(\"Window Opacity\"\) [{].*?settingsControlAnchor\([.]windowOpacity, state: state\)\n\n", re.S), ""),
    ],
    "StorageDownloadsSettingsPage.swift": [
        (re.compile(r"            Toggle\(\n *\"Reveal completed downloads in Finder\".*?revealCompletedDownloads, state: state\)\n", re.S), ""),
    ],
    "NotificationsSettingsPage.swift": [
        (re.compile(r"GridRow [{]"), "PadGridRow {"),
        (re.compile(r'"Desktop notifications"'), '"Notifications"'),
        (re.compile(r'"Dock badge"'), '"App icon badge"'),
        (re.compile(r"(            NotificationSoundSettingsSection\()"), r"            PadBackgroundCheckSection()\n\1"),
    ],
    "SettingsCatalog+Notifications.swift": [
        (re.compile(r'"Desktop notifications"'), '"Notifications"'),
        (re.compile(r'"Dock badge"'), '"App icon badge"'),
    ],
    "DiagnosticsSettingsServices.swift": [
        (re.compile(r'"Desktop notifications while'), '"Notifications while'),
    ],
    "DiagnosticsSettingsPage.swift": [
        (re.compile(r'Text\("macOS (\\[(]summary[.]system[.]macOSVersion\))"\)'), lambda m: f'Text(verbatim: "\\(PadSettings.systemName) {m.group(1)}")'),
        (re.compile(r'Text\("Mac"\)'), 'Text(verbatim: "Device")'),
    ],
    "SoftwareUpdateOverviewSection.swift": [
        (re.compile(r"                Button\(\"Check Now…\"\) [{].*?checkForUpdatesControlID, state: state\)\n", re.S), ""),
        (re.compile(r'Text\("Updates · [^\n]*"\)'), 'Text(verbatim: "Version")'),
    ],
    "VoiceAudioSettingsSection.swift": [
        (re.compile(r"[.]frame\(width: InterfaceScale[.]metric\(520\), height: InterfaceScale[.]metric\(16\)\)"),
         ".frame(maxWidth: InterfaceScale.metric(520))\n        .frame(height: InterfaceScale.metric(16))"),
        (re.compile(r"(( *)[.]buttonStyle\([.]bordered\)\n)( *[.]disabled\(model[.]activeVoiceChannel != nil\))"), lambda m: f"{m.group(1)}{m.group(2)}.fixedSize()\n{m.group(3)}"),
    ],
    "GradientThemeEditor.swift": [
        # Too narrow for the dials beside the wheel, or the buttons beside the title.
        (re.compile(r"(            HStack\(alignment: [.]center, spacing: 0\) [{]\n)( *CircularThemeControl\(.*?[.]settingsControlAnchor\([.]themeBrightness\)\n)( *GradientHuePicker\(.*?\n                    \)\n)( *CircularThemeControl\(.*?[.]settingsControlAnchor\([.]themeSaturation\)\n)            [}]\n", re.S),
         lambda m: "            ViewThatFits(in: .horizontal) {\n" + m.group(1) + m.group(2) + m.group(3) + m.group(4) + "            }\n            VStack(spacing: InterfaceScale.metric(20)) {\n" + m.group(3) + "            HStack {\n" + m.group(2) + m.group(4) + "            }\n            }\n            }\n"),
        (re.compile(r"(        HStack\(alignment: [.]center\) [{]\n)( *VStack\(alignment: [.]leading, spacing: InterfaceScale[.]metric\(3\)\) [{].*?\n            [}]\n)( *Spacer\([^\n]*\n)( *HStack\(spacing: InterfaceScale[.]metric\(8\)\) [{].*?\n            [}]\n)        [}]\n", re.S),
         lambda m: "        ViewThatFits(in: .horizontal) {\n" + m.group(1) + m.group(2) + m.group(3) + m.group(4) + "        }\n        VStack(alignment: .leading, spacing: InterfaceScale.metric(12)) {\n" + m.group(2) + m.group(4) + "        }\n        }\n"),
    ],
    "MediaViewerControls.swift": [
        # Beside the buttons, on a phone.
        (re.compile(r"maxWidth: InterfaceScale[.]metric\(260\)"), "maxWidth: min(InterfaceScale.metric(260), PadLayout.windowWidth - 228)"),
        (re.compile(r"(format: [.]dateTime[.]day\(\)[^\n]*\n( *)\)\n)"), lambda m: m.group(1) + m.group(2) + ".lineLimit(1)\n"),
    ],
    "FriendsView.swift": [
        (re.compile(r"        Group [{]\n(            if model[.]isMessageRequestsPresented.*?\n            [}]\n)        [}]\n", re.S),
         lambda m: "        VStack(spacing: 0) {\n            PadFriendsSections(model: model)\n            Group {\n" + m.group(1) + "            }\n            .frame(maxHeight: .infinity)\n        }\n"),
        (re.compile(r"[.]ignoresSafeArea\([.]container, edges: [.]top\)"), ".ignoresSafeArea(.container, edges: .bottom)"),
        (re.compile(r"private (struct FriendRowControls)"), lambda m: m.group(1)),
        (re.compile(r"(        let query = model[.]friendsSearchText\n)(        NativeMemberListView\(.*?contentIdentity: [^\n]*\n        \)\n)", re.S),
         lambda m: m.group(1) + "        Group {\n            if model.friendsSection == .pending {\n                PadFriendRequests(model: model, sections: projection.displaySections) { selectMember($0) }\n            } else {\n" + re.sub(r"selectMember: [{] member in\n.*?\n            [}],", "selectMember: { selectMember($0) },", m.group(2), count=1, flags=re.S) + "            }\n        }\n"),
        (re.compile(r"(private struct FriendsListView: View [{]\n    let model: AppModel\n)"), lambda m: m.group(1) + """
    private func selectMember(_ member: Member) {
        guard let row = model.friends.row(for: member.id) else { return }
        if row.relationship.type == .friend {
            model.openDirectMessage(with: row.user)
        } else if row.relationship.type == .incomingRequest, row.relationship.note != nil,
                  !model.friends.revealedRequestIDs.contains(row.id) {
            model.friends.revealRequest(row.id)
        } else { model.showFriendProfile(row) }
    }
"""),
    ],
    # PadProfileColumns.swift stacks the columns on a phone.
    "ProfileExpandedSurface.swift": [
        (re.compile(r"/// Propose each column's real width.*?private struct ProfileExpandedColumns: Layout [{].*?\n[}]\n", re.S), ""),
    ],
    "ExpandedProfileView.swift": [
        # Over the whole profile, as its widgets are not always at the top.
        (re.compile(r"(                [.]clipped\(\)\n)(                [.]overlay\(alignment: [.]topTrailing\) [{].*?\n                [}]\n)(        [}]\)\n)", re.S),
         lambda m: m.group(1) + m.group(3) + m.group(2)),
    ],
    "MemberProfilePopover.swift": [
        # A popover taller than the window is cut off, and its last rows can't be scrolled to.
        (re.compile(r"(contentHeight [+] surfaceInset [*] 2,\s*)maximumPopoverHeight"), r"\1PadLayout.fitHeight(maximumPopoverHeight, margin: 110)"),
        (re.compile(r"[.]frame\(width: Self[.]preferredWidth, height: maximumPopoverHeight, alignment: [.]top\)"), ".frame(width: Self.preferredWidth).frame(maxHeight: maximumPopoverHeight, alignment: .top)"),
    ],
}


# What a Mac calls something, and what it is here.
WORDING = [
    ("This account requires an MFA method SakuraCord cannot complete natively. Use the official Discord client.",
     "This account needs a passkey or security key, which iOS keeps for the Discord app. Choose Continue in Discord App."),
    ("on this Mac", "on this device"),
    ("in Finder", "in Files"),
    ("No folder selected", "In the Files app, under SakuraCord"),
    ("Right-click any", "Touch and hold any"),
    ("macOS authorization", "system authorization"),
    ("Denied by macOS", "Denied in Settings"),
    ("macOS notification permissions", "System notification permissions"),
    ("voice message — click to start", "voice message — tap to start"),
    ("from macOS Keychain", "from the Keychain"),
    ("if macOS asks", "if asked"),
    ("reserved by the macOS application menu", "reserved by the system"),
    # Only Documents appears in the Files app, and a Downloads folder does not exist.
    ("URL.downloadsDirectory", "URL.documentsDirectory"),
]

# File rules that changed nothing: upstream moved the code they rewrite.
UNMATCHED: list[str] = []


def transform(text: str, name: str = "") -> str:
    text = REMOVED_IMPORTS.sub("", text.replace("\r\n", "\n"))
    if name.startswith("SettingsCatalog+"):
        text = text.replace("macOS", "iOS").replace("on this Mac", "on this device")
    for pattern, replacement in FILE_RULES.get(name, []):
        text, count = pattern.subn(replacement, text)
        if not count:
            UNMATCHED.append(f"{name}: {pattern.pattern[:110]!r}")
    for pattern, replacement in RULES:
        text = pattern.sub(replacement, text)
    text = text.replace("__KEEP", "")
    for old, new in WORDING:
        text = text.replace(old, new)
    # SwiftUI re-exports AppKit on macOS, so files may rely on it implicitly.
    return "import AppKitShim\n" + text


def write_if_changed(path: pathlib.Path, text: str) -> None:
    if not path.exists() or path.read_text() != text:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)


def write_metal_sources(expected: set) -> None:
    sources = {
        "signInLight": MAC / "Resources/SignInLight.metal",
        "welcomePetals": MAC / "Resources/WelcomePetals.metal",
    }
    body = "".join(
        f'    static let {name} = #"""\n{path.read_text().replace(chr(13), "")}\n"""#\n'
        for name, path in sources.items()
    )
    relative = pathlib.Path("MetalSources.swift")
    expected.add(relative)
    write_if_changed(OUT / relative, f"enum SakuraMetalSources {{\n{body}}}\n")


def sync_asset_catalog() -> None:
    """Copies the macOS asset catalog; actool leaves images of the mac idiom out of an iOS build."""
    if CATALOG.exists():
        shutil.rmtree(CATALOG)
    shutil.copytree(MAC / "Resources/Assets.xcassets", CATALOG)
    for contents in CATALOG.rglob("Contents.json"):
        contents.write_text(re.sub(r'("idiom"\s*:\s*)"mac"', r'\1"universal"', contents.read_text()))


def main() -> None:
    expected = set()
    sync_asset_catalog()
    write_metal_sources(expected)
    sources = [source for folder in FOLDERS for source in sorted((MAC / folder).rglob("*.swift"))]
    for source in sources:
        relative = source.relative_to(MAC)
        override = OVERRIDES / relative
        expected.add(relative)
        text = override.read_text().replace("import AppKit\n", "import AppKitShim\n") if override.exists() else transform(source.read_text(), source.name)
        write_if_changed(OUT / relative, text)
    for stale in OUT.rglob("*.swift"):
        if stale.relative_to(OUT) not in expected:
            stale.unlink()
    present = {path.name for path in expected}
    UNMATCHED.extend(f"{name}: no such file" for name in FILE_RULES if name not in present)
    for override in OVERRIDES.rglob("*.swift"):
        if override.relative_to(OVERRIDES) not in expected:
            UNMATCHED.append(f"{override.relative_to(OVERRIDES)}: overrides nothing")
    for problem in UNMATCHED:
        print(f"sync_sources: unmatched rule: {problem}", file=sys.stderr)
    if UNMATCHED:
        sys.exit(1)


if __name__ == "__main__":
    main()
