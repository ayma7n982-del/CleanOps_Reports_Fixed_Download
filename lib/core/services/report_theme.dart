import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Presentation tokens only. Geometry (logos, photos, stamp, watermark) has
/// named exceptions to the text/spacing scales; operational counts live elsewhere.
class ReportTheme {
  static const primary = PdfColor.fromInt(0xFF126354);
  static const ink = PdfColor.fromInt(0xFF182D3E);
  static const muted = PdfColor.fromInt(0xFF62736F);
  static const rule = PdfColor.fromInt(0xFFD3E2DF);
  static const wash = PdfColor.fromInt(0xFFF1F7F5);
  static const secondary = PdfColor.fromInt(0xFF93B7AC);
  static const paper = PdfColor.fromInt(0xFFFFFFFF);
  static const warning = PdfColor.fromInt(0xFF9C5815);
  static const warningWash = PdfColor.fromInt(0xFFFFF5E9);
  static const title = 18.0, section = 12.0, subheading = 10.0;
  static const body = 9.5, caption = 7.5, kpi = 20.0;
  static const s4 = 4.0, s8 = 8.0, s12 = 12.0, s20 = 20.0;
  static const radius = 6.0, stroke = .5;
  static const marginX = 28.0, marginY = 30.0;
  static const pageMargin = pw.EdgeInsets.symmetric(horizontal: marginX, vertical: marginY);
  static const logoHeight = 30.0, logoWidth = 72.0, compactLogoWidth = 36.0;
  static const kpiHeight = 80.0, stampSize = 60.0, signatureLineWidth = 100.0;
  static const signatureReserve = 140.0, sectionReserve = 100.0, fieldReserve = 60.0;
  static const watermarkAngle = -.5, watermarkOpacity = .08, watermarkSize = 42.0;
  static const captionInlineLimit = 140;
  static double get photoWidth => (PdfPageFormat.a4.width - marginX * 2 - s4 * 4 - stroke * 4) / 2;
  static double get photoHeight => photoWidth * 3 / 4;

  static List<double> tableWeights(List<String> headings) => headings.length!=5
    ? List.filled(headings.length,1.0)
    : headings.first=='اسم العامل' ? const [3.4,1.6,1.1,1.1,2.8] : const [3.4,1.1,1.1,1.1,2.0];

  static String statusLabel(String raw, {bool english = false}) => switch(raw) {
    'approved' => english ? 'Approved' : 'معتمد',
    'closed' => english ? 'Closed' : 'مغلق',
    'submitted' => english ? 'Under review' : 'مرسل للمراجعة',
    'needs_edits' => english ? 'Needs edits' : 'بحاجة إلى تعديل',
    _ => english ? 'Draft' : 'مسودة',
  };
  static PdfColor statusInk(String raw) => switch(raw) {
    'approved' || 'submitted' => primary,
    'needs_edits' => warning,
    _ => muted,
  };
  static pw.Widget chip(String status, pw.Font font, {bool english = false}) => pw.Container(
    padding: const pw.EdgeInsets.symmetric(horizontal: s8, vertical: s4),
    decoration: pw.BoxDecoration(color: status == 'needs_edits' ? warningWash : wash,
      borderRadius: pw.BorderRadius.circular(radius)),
    child: pw.Text(statusLabel(status,english:english),
      textDirection:english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
      style:pw.TextStyle(font:font,fontSize:caption,color:statusInk(status))));
}

/// PDF containers inherit the child's spanning behavior. Block it explicitly
/// after measuring a short title + first-row group against the full page.
class ReportKeepTogether extends pw.StatelessWidget {
  final pw.Widget child;
  ReportKeepTogether(this.child);
  @override
  pw.Widget build(pw.Context context) => child;
  @override
  bool get canSpan => false;
  @override
  bool get hasMoreWidgets => false;
}
