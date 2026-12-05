import 'package:pdf/pdf.dart';

/// Shared print colors and sizes for the official report layouts.
abstract final class ReportTheme {
  static const ink = PdfColor.fromInt(0xFF14201F);
  static const muted = PdfColor.fromInt(0xFF4A5C5A);
  static const primaryArgb = 0xFF0F5F5A;
  static const primary = PdfColor.fromInt(primaryArgb);
  static const primaryStrong = PdfColor.fromInt(0xFF084A46);
  static const primarySoft = PdfColor.fromInt(0xFFE6F1EF);
  static const line = PdfColor.fromInt(0xFFCDD9D7);
  static const alternateRow = PdfColor.fromInt(0xFFF7FAF9);
  static const absent = PdfColor.fromInt(0xFFA8261D);
  static const absentSoft = PdfColor.fromInt(0xFFFBEAE8);
  static const leaveArgb = 0xFFB8C4C2;
  static const absentAccentArgb = 0xFFE29A93;
  static const leave = PdfColor.fromInt(leaveArgb);
  static const absentAccent = PdfColor.fromInt(absentAccentArgb);

  static const logoHeight = 34.0;
  static const titleSize = 18.0;
  static const institutionSize = 9.5;
  static const metadataSize = 8.5;
  static const footerSize = 8.0;
  static const signatureSize = 9.0;
}
