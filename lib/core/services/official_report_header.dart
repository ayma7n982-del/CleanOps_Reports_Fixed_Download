import 'package:pdf/widgets.dart' as pw;
import 'report_format.dart';
import 'report_theme.dart';

/// Shared identity; compact continuation pages are selected by the daily renderer.
pw.Widget officialReportHeader({
  required pw.Font regular, required pw.Font bold, required String title,
  required DateTime issuedAt, String municipality = '', String council = '',
  pw.ImageProvider? municipalityLogo, pw.ImageProvider? councilLogo,
  pw.ImageProvider? unicefLogo, bool english = false,
  List<String> details = const [], String reportNumber = '',
  bool compact = false, String status = '', String notice = '',
}) {
  final direction = english ? pw.TextDirection.ltr : pw.TextDirection.rtl;
  // Keep all three institutional columns aligned. The council name is a
  // fallback only when its logo has not been configured.
  final institutions = [
    (municipality.trim(), municipalityLogo, true),
    (council.trim(), councilLogo, councilLogo == null),
    (english ? 'UNICEF' : 'اليونيسف', unicefLogo, true),
  ];
  pw.Widget text(String value,{bool strong=false,double size=ReportTheme.caption}) => pw.Text(value,
    textDirection:direction, textAlign:english ? pw.TextAlign.left : pw.TextAlign.right,
    style:pw.TextStyle(font:strong ? bold : regular,fontSize:size,color:ReportTheme.ink));
  pw.Widget number() => pw.Row(mainAxisSize:pw.MainAxisSize.min,children:[
    text(english ? 'Report number: ' : 'رقم التقرير: '),
    pw.Text(reportNumber,textDirection:pw.TextDirection.ltr,
      style:pw.TextStyle(font:regular,fontSize:ReportTheme.caption,color:ReportTheme.ink)),
  ]);
  final logos=institutions.where((v)=>v.$2!=null).toList();
  return pw.Directionality(textDirection:direction,child:pw.Padding(
    padding:const pw.EdgeInsets.only(bottom:ReportTheme.s12),
    child:pw.Column(crossAxisAlignment:pw.CrossAxisAlignment.start,children:[
      pw.Container(height:ReportTheme.stroke,color:ReportTheme.primary),
      pw.SizedBox(height:ReportTheme.s8),
      if(compact) ...[
        pw.Row(crossAxisAlignment:pw.CrossAxisAlignment.center,children:[
          if(logos.isNotEmpty) ...[
            pw.Image(logos.first.$2!,width:ReportTheme.compactLogoWidth,
              height:ReportTheme.logoHeight,fit:pw.BoxFit.contain),
            pw.SizedBox(width:ReportTheme.s8),
          ],
          pw.Expanded(child:pw.Column(crossAxisAlignment:pw.CrossAxisAlignment.start,children:[
            text(title,strong:true,size:ReportTheme.section),
            if(reportNumber.isNotEmpty) ...[pw.SizedBox(height:ReportTheme.s4),number()],
          ])),
        ]),
      ] else ...[
        pw.Container(padding:const pw.EdgeInsets.all(ReportTheme.s8),color:ReportTheme.wash,
          child:pw.Row(crossAxisAlignment:pw.CrossAxisAlignment.center,children:[
            for(final (name,logo,showName) in institutions) pw.Expanded(child:pw.Column(children:[
              pw.SizedBox(height:ReportTheme.logoHeight,child:logo==null ? null : pw.Image(logo,
                width:ReportTheme.logoWidth,height:ReportTheme.logoHeight,fit:pw.BoxFit.contain)),
              pw.SizedBox(height:ReportTheme.s4),
              if(showName && name.isNotEmpty) pw.Text(name,maxLines:1,
                textAlign:pw.TextAlign.center,textDirection:direction,
                style:pw.TextStyle(font:bold,fontSize:ReportTheme.caption,color:ReportTheme.ink)),
            ])),
          ])),
        pw.SizedBox(height:ReportTheme.s12),
        text(title,strong:true,size:ReportTheme.title),
        pw.SizedBox(height:ReportTheme.s8),
        pw.Wrap(spacing:ReportTheme.s12,runSpacing:ReportTheme.s4,children:[
          if(reportNumber.isNotEmpty) number(),
          for(final detail in ['${english ? 'Issue date' : 'تاريخ الإصدار'}: ${ReportFormat.date(ReportFormat.localInstant(issuedAt))}',...details])
            if(detail.trim().isNotEmpty) text(detail),
          if(status.isNotEmpty) ReportTheme.chip(status,bold,english:english),
        ]),
        if(notice.isNotEmpty) ...[
          pw.SizedBox(height:ReportTheme.s4),
          pw.Text(notice,textDirection:direction,
            style:pw.TextStyle(font:regular,fontSize:ReportTheme.caption,color:ReportTheme.warning)),
        ],
      ],
      pw.SizedBox(height:ReportTheme.s8),
      pw.Container(height:ReportTheme.stroke,color:ReportTheme.rule),
    ])));
}
