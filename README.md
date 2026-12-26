# Markdown Shelf

Markdown Shelf is a free, open source Markdown editor for the Mac, with companion apps that read your recent documents on an iPhone, iPad, Apple Vision Pro or Android phone.

It is built on [MacDown 3000](https://github.com/schuyler/macdown3000) by Schuyler Erle, which continues [MacDown](https://github.com/MacDownApp/macdown) by Tzu-ping Chung, which was inspired by [Mou](https://web.archive.org/web/20170109190855/http://25.io/mou/) by Chen Luo. See [Credits](#credits).

![The editor and its preview](assets/screenshot.png)

## Features

### On the Mac

- **Live preview** as you type, with GitHub Flavored Markdown: tables, task lists, strikethrough and fenced code blocks
- **Syntax highlighting** in code blocks, **math** in TeX notation, and **Mermaid** and **Graphviz** diagrams
- **Export** to PDF, Word and HTML
- **Project folders**: choose **File > Open Folder…** or run `mdshelf .` in Terminal to browse a folder in a sidebar
- **Open from GitHub**: open a public file, folder or repository by its address
- **Quick Look** previews of Markdown files in Finder
- Editor themes, preview styles, auto-completion and Jekyll front matter

### On your phone, iPad or Vision Pro

- Read the documents and project folders you opened on your Mac, straight over your own network
- No account and no server; the connection is encrypted and the phone can never change a file
- Documents you opened stay readable when the Mac is away
- Open public GitHub files, and share a document as a PDF, a web page or Markdown

See [Companion/README.md](Companion/README.md) for how to pair a phone and build the phone apps, and [Companion/PROTOCOL.md](Companion/PROTOCOL.md) for how the two talk.

## Download

Get the Mac app from the [latest release](https://github.com/tobyglenn/markdown-shelf/releases/latest): open the `.dmg` file and drag Markdown Shelf to Applications. It needs macOS 12 or later. The phone apps aren't in the app stores yet; you can [build them yourself](Companion/README.md#building).

## Requirements

- macOS 11 or later, on Apple silicon or Intel. Builds made with Xcode 27 need macOS 12 or later.
- iOS or iPadOS 17 or later, or visionOS 1 or later
- Android 8 or later

## Building the Mac app

You need Xcode, Git and [Bundler](https://bundler.io) with a current Ruby. In the folder that holds this file, run:

```bash
./setup.sh
```

It fetches the submodule and the libraries. Then open `Markdown Shelf.xcworkspace` in Xcode and run the `MarkdownShelf` scheme.

| Configuration | What it makes |
| --- | --- |
| `Debug` | A development copy with its own settings |
| `Release` | The app for direct download |
| `AppStore` | The sandboxed app for the Mac App Store, without an updater |

`Release` includes [Sparkle](https://sparkle-project.org) but checks for updates only when `MP_UPDATE_FEED` is set. To use it, set that and your own `SUPublicEDKey`.

Run the tests with:

```bash
xcodebuild test -workspace "Markdown Shelf.xcworkspace" -scheme MarkdownShelf
```

## Contributing

Bug reports and pull requests are welcome. Please search the existing issues first, and read [CONTRIBUTING.md](CONTRIBUTING.md) before sending code.

## Credits

Markdown Shelf stands on the work of the projects that came before it.

- **[MacDown 3000](https://github.com/schuyler/macdown3000)** by Schuyler Erle and contributors. Markdown Shelf for Mac is built directly on version 3000.0.9.
- **[MacDown](https://github.com/MacDownApp/macdown)** by Tzu-ping Chung and contributors, the editor that MacDown 3000 continues.
- **[Mou](https://web.archive.org/web/20170109190855/http://25.io/mou/)** by Chen Luo, the editor that inspired MacDown. Several editor themes and preview styles come from it.

This repository keeps their full commit history, so everyone who contributed to MacDown and MacDown 3000 stays credited for their work. Thank you to all of them.

Markdown Shelf is a separate project. The people above don't make or support it, so please report its problems here and not to them.

It also uses these open source projects:

| Project | What it does here |
| --- | --- |
| [Hoedown](https://github.com/hoedown/hoedown) | Turns Markdown into HTML |
| [PEG Markdown Highlight](https://github.com/ali-rantakari/peg-markdown-highlight) | Highlights the editor |
| [Prism](https://prismjs.com) | Highlights code in the preview |
| [Mermaid](https://mermaid.js.org), [Graphviz](https://graphviz.org) and [Viz.js](https://github.com/mdaines/viz-js) | Draw diagrams |
| [MathJax](https://www.mathjax.org) | Draws math |
| [handlebars-objc](https://github.com/Bertrand/handlebars-objc) | Fills in page templates |
| [LibYAML](https://pyyaml.org/wiki/LibYAML) and [YAML.framework](https://github.com/mirek/YAML.framework) | Read front matter |
| [MASPreferences](https://github.com/shpakovski/MASPreferences) and [PAPreferences](https://github.com/dhennessy/PAPreferences) | Settings |
| [JJPluralForm](https://github.com/junjie/JJPluralForm) and [M13OrderedDictionary](https://github.com/Marxon13/M13OrderedDictionary) | Text and data helpers |
| [GBCli](https://github.com/tomaz/GBCli) | The `mdshelf` command |
| [Sparkle](https://sparkle-project.org) | Updates in the direct download |
| [markdown-it](https://github.com/markdown-it/markdown-it), with its [footnote](https://github.com/markdown-it/markdown-it-footnote) and [task list](https://github.com/revin/markdown-it-task-lists) plugins | Turns Markdown into HTML on phones |
| [DOMPurify](https://github.com/cure53/DOMPurify) and [highlight.js](https://highlightjs.org) | Clean and highlight documents on phones |
| [ZXing](https://github.com/zxing/zxing) and [ZXing Android Embedded](https://github.com/journeyapps/zxing-android-embedded) | Scan the pairing code on Android |

Problems in one of these are best reported to that project.

## Privacy

Markdown Shelf doesn't collect any data. See [PRIVACY.md](PRIVACY.md).

## License

Markdown Shelf is released under the [MIT License](LICENSE.md). The original license and copyright notice are in [LICENSE/macdown.txt](LICENSE/macdown.txt), and the licenses of the components it uses are in the same [LICENSE](LICENSE) folder. The phone apps list theirs in [Companion/web/vendor/LICENSES.md](Companion/web/vendor/LICENSES.md).

The following editor themes and CSS files are extracted from [Mou](http://mouapp.com), courtesy of Chen Luo:

* Mou Fresh Air
* Mou Fresh Air+
* Mou Night
* Mou Night+
* Mou Paper
* Mou Paper+
* Tomorrow
* Tomorrow Blue
* Tomorrow+
* Writer
* Writer+
* Clearness
* Clearness Dark
* GitHub
* GitHub2
