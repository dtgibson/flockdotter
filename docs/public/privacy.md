# Flock Dotter privacy policy

Last updated: 24 December 2026.

Flock Dotter processes your selected photos and counts on your device. The app has no account, advertising, tracking, analytics service or developer-operated server. The app does not send photos, marker coordinates, or counts to the developer or a third party.

## Photos and files you choose

Use the system Photos picker or Files picker to choose an image. Flock Dotter receives the selected item; it does not request access to your entire Photos library. A Files or Photos provider may download your selection from its own cloud service under that provider’s terms. Flock Dotter copies the selected image into its local workspace without changing the original bytes. This copy keeps any embedded metadata, including location information. Flock Dotter does not request your device’s location.

## Local storage

The app retains one active photo and its committed markers in app-local recovery storage so you can continue after relaunching. It requests that the recovery directory be excluded from system backups; backup behavior is ultimately controlled by the operating system. Appearance and connection preferences are stored locally. Undo history lasts for the current session.

## Exports and clearing

You choose whether and where to save editable count JSON, an unchanged original-photo copy, or an annotated PNG. JSON contains the original filename, image dimensions, a hash identifying the image, and marker identifiers and positions within the photo. An original-photo copy retains any embedded metadata, including location information. Annotated PNGs do not copy camera GPS tags. Check filenames and visible details before sharing. They can still reveal a location. Your chosen destination or file provider may sync or share exported files according to its settings.

**Clear workspace** requires confirmation and removes the active workspace and its local recovery. It does not delete the original in Photos/Files, any exported files, or copies held by another provider. Export anything you want to keep before clearing, replacing the workspace or removing the app. The app has no remote copy from which the developer can restore your work.

## Links and support

Opening the source, license or support links uses your browser and network connection. GitHub and any linked website have their own privacy policies. If you voluntarily submit a support report, the information you include is visible to its recipient; public GitHub issues are public. Do not include private photographs, precise sensitive wildlife locations or personal information in a public report.

For privacy questions or support, email [developer@dtgibson.com](mailto:developer@dtgibson.com). Email is handled outside the app by the sender’s and recipient’s email providers. See [Flock Dotter support](https://github.com/dtgibson/flockdotter/blob/main/docs/public/support.md). Source and policy changes are available in the [source repository](https://github.com/dtgibson/flockdotter).

The app bundles a privacy manifest describing the local system APIs it uses and declaring no tracking or collected data types. See the [implementation notes](privacy-implementation.md) for the source-level mapping.
