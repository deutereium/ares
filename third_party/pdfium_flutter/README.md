# pdfium_flutter (vendored)

Upstream: `pdfium_flutter 0.1.9` from
<https://github.com/espresso3389/pdfrx/tree/master/packages/pdfium_flutter>.

Vendored unchanged except for `pubspec.yaml` and the library doc comment in
`lib/pdfium_flutter.dart` (the named `library` directive was dropped to satisfy
the app's analyzer):

- Removed the `android` and `ios` plugin platforms and their native sources, so
  mobile builds do not bundle `libpdfium.so`. Android renders PDFs through its
  own `attachment_pdf` MethodChannel instead.
- Dropped `resolution: workspace` so the package resolves as a normal path
  dependency.

`pdfrx` depends on `pdfium_flutter` only to bundle native PDFium binaries for
desktop; its Dart code loads PDFium through `pdfrx_engine` directly. The
`dependency_overrides` entry in the app's `pubspec.yaml` points here.

Keep `lib/`, `linux/`, `windows/`, and `darwin/` in sync with upstream when
upgrading `pdfrx`.
