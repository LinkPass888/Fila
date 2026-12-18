<p align="center">
  <a href="README.md">English</a> |
  <a href="README_zh-Hans.md">简体中文</a>
</p>

# Fila

Browse, organize, and edit files on your iPhone or iPad.

![Preview](./Documentation/screenshots.png)

## Install

Download the latest `Fila_<version>.ipa` from [GitHub Releases](https://github.com/owngoal-dev/Fila/releases) and sideload it with AltStore, SideStore, or Sideloadly.

| Installation | Package | File access |
| --- | --- | --- |
| AltStore, SideStore, or Sideloadly | `Fila_<version>.ipa` | Fila’s own files, files you import, network shares, and sandbox-escaped paths when available |

Requires iOS 18 or later. The `.ipa` is built without the privileged, Applications and Music modules; on supported systems it can enable the sandbox escape described below.

When sideloading, provision the same App Group for Fila, its Files extension, and its Save to Fila extension.

## Sandbox escape

On supported iOS versions, the sideloaded `.ipa` can enable a sandbox escape to reach paths owned by `mobile` outside Fila’s container. Open Settings → Sandbox Escape to choose the escape method:

- **Automatic** (default): uses worse_query and falls back to hotd0g when it fails.
- **Prefer hotd0g**: tries hotd0g first and falls back to worse_query when hotd0g has no FileProvider carrier.
- **Only worse_query**: never uses hotd0g.

On iOS 18, worse_query does not exist, so hotd0g is always used; hotd0g needs a FileProvider carrier on iOS 18. worse_query requires a provisioning profile that includes an App Group. hotd0g can also import tokens issued by the [blobswap](https://github.com/YangJiiii/blobswap) helper app to open the covered paths without the hotd0g XPC chain.

When the escape is unavailable, Fila fails closed and remains limited to its own Documents folder.

## Features

- **Organize**: Copy, move, rename, and delete files. Deleted items go to Trash by default, where you can restore them. Keep folders open in tabs, drag items between tabs and into other apps, and return to saved or recently visited locations through Favorites and Recents.
- **Search**: Find files and folders by name. Search does not look inside file contents.
- **Network shares**: Add SMB servers in Settings → Servers. Saved shares appear in the sidebar and browse like any other folder.
- **Apps**: Browse installed apps and open their bundle or data folder when your installation allows it. Install `.ipa` packages straight from the file list.
- **View and edit**: Edit text with syntax highlighting, find and soft wrap, and edit property lists. Preview images and PDFs, play audio and video, inspect binaries in hex, and read Mach-O details. Browse the Music library, import audio into it, and delete tracks.
- **Archives**: Browse and extract ZIP, TAR, 7z, RAR, xar, cpio, ISO, CAB, LHA, and ar; 7z and RAR are read-only. Create ZIP and TAR archives, with gzip, bzip2, xz, LZMA, lzip, Zstandard, or LZ4 compression and a choice of three compression levels. A ZIP archive can be encrypted with AES-256 or ZipCrypto.
- **Share**: Import files and photos, download from a URL, share with other apps, or publish a folder over the network through a browser or WebDAV client. Save to Fila in another app’s share sheet sends files to Fila’s Inbox.
- **Files app**: On iOS 16 or later, open Fila documents from the Files app. Files cannot use the sandbox escape.
- **Inspect**: Read and change permissions, owner, flags, and extended attributes in Properties, and calculate checksums. Watch copies and downloads in Tasks, and read Fila’s own log in Settings.
- **Deletion protection**: Fila refuses to delete, move, or replace key system folders. Everything inside them stays editable.

Available folders and actions depend on how you install Fila. The interface is available in 13 languages: Arabic, English, French, German, Italian, Japanese, Korean, Portuguese (Brazil), Russian, Simplified Chinese, Spanish, Traditional Chinese, and Vietnamese.

## Using Fila

Tap a folder to browse it or a file to open it. Tapping a ZIP, 7z, RAR, or TAR archive extracts it into the same folder; to look inside instead, touch and hold it and choose Preview. An `.ipa` opens on a tap. Touch and hold an item for Copy, Move, Rename, and Properties. Use Select to work with several items at once.

Deleted items go to Trash by default. Open Trash and choose Put Back to restore an item. To delete without the Trash, turn off Settings → General → File Operations → Use Trash. Delete Permanently and Empty Trash cannot be undone.

To share a folder with another device, open Settings → File Sharing. Choose a folder, set a user name, password, and port, and turn on sharing. The user name is `fila` and the port is 8080 unless you change them. Fila shows the resulting address and a QR code to scan. On the other device connected to the same network, open that address in a browser or WebDAV client and sign in. Turn on Keep Sharing in Background to keep serving while Fila is not on screen. The connection is not encrypted, so share only on a network you trust.

To reach a network share, open Settings → Servers, add an SMB server with its address and credentials, and it appears in the sidebar. The same page edits and removes saved servers.

## Links and Shortcuts

Use `fila://` links in Shortcuts or other apps to open a folder, file, or screen. The destination must be reachable in your Fila installation. A `fila://` link only navigates or inspects; no link modifies or deletes files.

| Link | Opens |
| --- | --- |
| `fila://` | Fila, keeping the current screen or restoring it on launch |
| `fila://view/var/mobile/Documents` | A folder directly; a file is selected in its parent folder without preview |
| `fila:///var/mobile/Documents` | The Documents folder; a file is selected in its parent folder |
| `fila://open?path=/var/mobile` | The specified folder; a file is selected in its parent folder |
| `fila://open?path=/var/mobile&tab=new` | The folder in a new tab, or the tab already showing it; a file's parent folder is opened the same way, and the file is selected in a new tab |
| `fila://reveal?path=/etc/hosts` | The folder that contains the file |
| `fila://view?path=/etc/hosts` | The file in its viewer |
| `fila://info?path=/etc/hosts` | The file’s properties |
| `fila://search?query=hosts` | A name search starting at `/` |
| `fila://search?query=hosts&path=/etc` | A name search within `/etc` |
| `fila://app?bundle=com.example.thing` | The app’s bundle folder |
| `fila://app?bundle=com.example.thing&container=data` | The app’s data folder |
| `fila://apps` | Applications |
| `fila://settings` | Settings |

For `fila://view/…`, an explicit `path` query parameter takes precedence and keeps the existing viewer behavior. URL paths are decoded once.

Fila also adds twelve actions to Shortcuts. Seven of them read: Open in Fila, Reveal in Fila, Open App Container, Get File Info, List Folder, Find Files, and Get Text from File. Five of them write: Create Folder, Copy Item, Move Item, Delete Item, and Write Text to File.

## Build from Source

```sh
make check            # project and packaging validation
make harness          # the test suite, on the Mac
make ipa              # build and package the sandboxed .ipa
make sim              # Debug build onto the booted simulator
```

`make check` needs xcodebuild, ldid, and zip; building the web UI also needs npm.

Contributor notes are in [AGENTS.md](AGENTS.md).

## Acknowledgements

This fork builds on [hotd0g](https://github.com/lostfnm/hotd0g) by Simon Münch, [worse_query](https://github.com/forcequitOS/worse_query) by Taj C, and [blobswap](https://github.com/YangJiiii/blobswap). Their notices are recorded in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES/README.md).

## License

Fila is distributed under the [GNU General Public License v3.0 or later](LICENSE). Third-party notices are in [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES/README.md).

Join the community on [Discord](https://discord.gg/vqhDEep2mN).
