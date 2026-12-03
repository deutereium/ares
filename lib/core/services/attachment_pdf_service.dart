import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, compute, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';

import 'remote_files_client.dart' show maxAttachmentDownloadBytes;

/// Whether this platform can render PDF previews inline.
bool get attachmentPdfPreviewSupported =>
    !kIsWeb &&
    const {
      TargetPlatform.android,
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }.contains(defaultTargetPlatform);

/// A native renderer handle, not a filesystem path. Android owns its cache
/// file and descriptor, and serialises open/render/close off the UI thread.
/// Desktop platforms keep an in-memory pdfrx document instead.
class AttachmentPdfDocument {
  AttachmentPdfDocument._(this.id, this.pageCount) : _desktop = null;

  AttachmentPdfDocument._desktop(PdfDocument document)
    : _desktop = document,
      id = '',
      pageCount = document.pages.length;

  static const channel = MethodChannel(
    'com.hermesagent.hermes_android/attachment_pdf',
  );
  static const maxPageWidth = 1536;
  static const maxPageDimension = 2048;
  static const maxPagePixels = 4 * 1024 * 1024;
  static const maxPngBytes = 16 * 1024 * 1024;
  static const maxPages = 1000;
  final String id;
  final int pageCount;
  final PdfDocument? _desktop;
  Future<Uint8List>? _desktopRender;
  var _closed = false;

  static Future<AttachmentPdfDocument> open(Uint8List bytes) async {
    if (bytes.isEmpty || bytes.length > maxAttachmentDownloadBytes) {
      throw const FormatException('PDF exceeds preview bounds');
    }
    final result = await channel.invokeMapMethod<String, dynamic>('open', {
      'bytes': bytes,
    });
    final id = result?['id'];
    final pages = result?['pageCount'];
    if (id is! String ||
        id.isEmpty ||
        pages is! int ||
        pages < 1 ||
        pages > maxPages) {
      if (id is String && id.isNotEmpty) {
        await channel.invokeMethod<void>('close', {'id': id});
      }
      throw const FormatException('Invalid PDF preview handle');
    }
    return AttachmentPdfDocument._(id, pages);
  }

  /// Opens a desktop PDF with pdfrx, rendering pages in-process.
  static Future<AttachmentPdfDocument> openDesktop(Uint8List bytes) async {
    if (bytes.isEmpty || bytes.length > maxAttachmentDownloadBytes) {
      throw const FormatException('PDF exceeds preview bounds');
    }
    await pdfrxFlutterInitialize();
    final document = await PdfDocument.openData(bytes);
    if (document.pages.isEmpty || document.pages.length > maxPages) {
      await document.dispose();
      throw const FormatException('Invalid PDF page count');
    }
    return AttachmentPdfDocument._desktop(document);
  }

  Future<Uint8List> render(int page) async {
    if (_closed || page < 0 || page >= pageCount) {
      throw StateError('PDF preview is closed or page is out of range');
    }
    final desktop = _desktop;
    if (desktop != null) {
      final future = _renderDesktop(desktop, page);
      _desktopRender = future;
      try {
        return await future;
      } finally {
        if (identical(_desktopRender, future)) _desktopRender = null;
      }
    }
    final result = await channel.invokeMapMethod<String, dynamic>('render', {
      'id': id,
      'page': page,
      'maxWidth': maxPageWidth,
      'maxHeight': maxPageDimension,
    });
    if (_closed) throw StateError('PDF preview closed during render');
    final bytes = result?['bytes'];
    final width = result?['width'];
    final height = result?['height'];
    if (bytes is! Uint8List || width is! int || height is! int) {
      throw const FormatException('Invalid rendered PDF page');
    }
    _validatePage(bytes, width, height);
    return bytes;
  }

  static void _validatePage(Uint8List bytes, int width, int height) {
    if (bytes.isEmpty ||
        bytes.length > maxPngBytes ||
        width < 1 ||
        height < 1 ||
        width > maxPageDimension ||
        height > maxPageDimension ||
        width * height > maxPagePixels) {
      throw const FormatException('Invalid rendered PDF page');
    }
  }

  Future<Uint8List> _renderDesktop(PdfDocument document, int page) async {
    final pdfPage = document.pages[page];
    final pageWidth = pdfPage.width;
    final pageHeight = pdfPage.height;
    if (!pageWidth.isFinite ||
        !pageHeight.isFinite ||
        pageWidth <= 0 ||
        pageHeight <= 0) {
      throw const FormatException('Invalid PDF page size');
    }
    var scale = math.min(
      maxPageWidth / pageWidth,
      maxPageDimension / pageHeight,
    );
    if (pageWidth * pageHeight * scale * scale > maxPagePixels) {
      scale = math.min(
        scale,
        math.sqrt(maxPagePixels / (pageWidth * pageHeight)),
      );
    }
    final width = math.max(1, (pageWidth * scale).round());
    final height = math.max(1, (pageHeight * scale).round());
    final image = await pdfPage.render(
      fullWidth: width.toDouble(),
      fullHeight: height.toDouble(),
    );
    if (image == null) {
      throw const FormatException('PDF page could not be rendered');
    }
    try {
      if (_closed) throw StateError('PDF preview closed during render');
      final png = await compute(_encodePng, (
        width: image.width,
        height: image.height,
        pixels: Uint8List.fromList(image.pixels),
      ));
      if (_closed) throw StateError('PDF preview closed during render');
      _validatePage(png, image.width, image.height);
      return png;
    } finally {
      image.dispose();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final desktop = _desktop;
    if (desktop != null) {
      try {
        await _desktopRender;
      } catch (_) {
        /* The render already failed; teardown still proceeds. */
      }
      await desktop.dispose();
      return;
    }
    await channel.invokeMethod<void>('close', {'id': id});
  }
}

typedef _PngPage = ({int width, int height, Uint8List pixels});

Uint8List _encodePng(_PngPage page) {
  final image = img.Image.fromBytes(
    width: page.width,
    height: page.height,
    bytes: page.pixels.buffer,
    bytesOffset: page.pixels.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.bgra,
  );
  return Uint8List.fromList(img.encodePng(image));
}
