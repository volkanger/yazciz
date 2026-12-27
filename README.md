# Yazçiz!

*Yaz, çiz!* is Turkish for "write, draw!". A nod to [Tuhi](https://github.com/tuhiproject/tuhi), Māori for the same.

An iPhone and iPad app for the Wacom Bamboo Spark, replacing the discontinued Wacom Inkspace. Pages sync over Bluetooth to your device and stay there. No account, no server.

## Features

- Pairs with the Spark and syncs when you press its button
- Keeps each page as raw pen data and as a PDF (Files app > On My iPhone > Yazçiz!)
- Saves an image of each page to Photos, dated when it was written (can be switched off)
- Copies PDFs to a folder you choose, such as one in iCloud Drive
- Deletes a page from the Spark only after its checksum matches and it is saved

## Status

Early. The protocol, decoder and storage pass tests against a simulated Spark. Syncing with a real Spark and saving to Photos are not verified yet.

Only the Bamboo Spark is supported. Slate and Folio are rejected.

The Spark talks to one app at a time: pairing here disconnects any other app.

## Install

Requires iOS 17 or later.

**Sideload:** get `Yazciz.ipa` from [yazciz.ger.llc/download](https://yazciz.ger.llc/download) and install it with [AltStore](https://altstore.io), [SideStore](https://sidestore.io) or [Sideloadly](https://sideloadly.io), which sign it with your own Apple ID. With a free Apple ID the app must be refreshed every 7 days.

**Build:** open `SparkSync.xcodeproj` in Xcode (the project keeps its working name). Put your team in `Local.xcconfig`:

    DEVELOPMENT_TEAM = XXXXXXXXXX

You may also need your own bundle identifier.

## Development

`SparkSync/Core` has no Bluetooth or UI code, so it can be tested on a Mac:

    swiftc -swift-version 5 SparkSync/Core/*.swift Tests/main.swift -o /tmp/sparktests && /tmp/sparktests Tests

`scripts/release.sh` builds the unsigned download and its source archive into `dist/`.

## Credits

The Bluetooth protocol and pen data format come from [Tuhi](https://github.com/tuhiproject/tuhi), which reverse-engineered them. Thank you to Peter Hutterer, Benjamin Tissoires and all Tuhi contributors. This repository's history starts from Tuhi's, and the test cases are generated with Tuhi's decoder.

Yazçiz! is not affiliated with Wacom. Wacom, Bamboo and Inkspace are trademarks of their owner.

## License

GPL-2.0-or-later, as Tuhi. See [COPYING](COPYING).
