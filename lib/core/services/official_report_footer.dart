import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const _rule = PdfColor.fromInt(0xFFD3E2DF);
const _ink = PdfColor.fromInt(0xFF182D3E);

pw.Widget officialReportFooter(
  pw.Context context, {
  required pw.Font font,
  bool english = false,
  String note = '',
}) {
  final page = context.pageNumber;
  final count = context.pagesCount;
  return pw.Directionality(
    textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
    child: pw.Container(
      padding: const pw.EdgeInsets.only(top: 6),
      decoration: const pw.BoxDecoration(
        border: pw.Border(top: pw.BorderSide(color: _rule, width: .5)),
      ),
      child: pw.Column(children: [
        if (note.isNotEmpty) ...[
          pw.Text(note, textAlign: pw.TextAlign.center,
            style: pw.TextStyle(font: font, fontSize: 7, color: _ink)),
          pw.SizedBox(height: 4),
        ],
        pw.Text(english ? 'Page $page of $count' : 'صفحة $page من $count',
          style: pw.TextStyle(font: font, fontSize: 7, color: _ink)),
      ]),
    ),
  );
}

const attendanceSignatureRoles = [
  'مشرف المجموعة', 'منسق البلدية', 'منسق مجلس الخدمات', 'مدير اليونسيف',
];

pw.Widget officialReportSignatures({
  required pw.Font font,
  required List<String> roles,
  List<String> names = const [],
  bool english = false,
}) => pw.Directionality(
  textDirection: english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
  child: pw.Container(
    padding: const pw.EdgeInsets.only(top: 12, bottom: 6),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < roles.length; i++)
          pw.Expanded(
            child: pw.Padding(
              padding: const pw.EdgeInsets.symmetric(horizontal: 8),
              child: pw.Column(children: [
                pw.SizedBox(height: 18),
                pw.Container(width: 100, height: .5, color: _rule),
                pw.SizedBox(height: 5),
                pw.Text(roles[i], textAlign: pw.TextAlign.center,
                  style: pw.TextStyle(font: font, fontSize: 8.5, color: _ink)),
                if (i < names.length && names[i].trim().isNotEmpty)
                  pw.Text(names[i], textAlign: pw.TextAlign.center,
                    style: pw.TextStyle(font: font, fontSize: 8, color: _ink)),
              ]),
            ),
          ),
      ],
    ),
  ),
);
