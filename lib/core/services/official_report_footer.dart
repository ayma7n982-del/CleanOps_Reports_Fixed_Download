import 'package:pdf/widgets.dart' as pw;
import 'report_theme.dart';

pw.Widget officialReportFooter(pw.Context context,{
  required pw.Font font, bool english=false, String note='',
  String reportNumber='', bool showTimeZone=false,
}) => pw.Directionality(textDirection:english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
  child:pw.Container(padding:const pw.EdgeInsets.only(top:ReportTheme.s8),
    decoration:const pw.BoxDecoration(border:pw.Border(top:pw.BorderSide(color:ReportTheme.rule,width:ReportTheme.stroke))),
    child:pw.Column(children:[
      if(note.isNotEmpty) ...[pw.Text(note,textAlign:pw.TextAlign.center,
        style:pw.TextStyle(font:font,fontSize:ReportTheme.caption,color:ReportTheme.muted)),pw.SizedBox(height:ReportTheme.s4)],
      pw.Row(children:[
        pw.Expanded(child:pw.Text(english ? 'Page ${context.pageNumber} of ${context.pagesCount}' : 'صفحة ${context.pageNumber} من ${context.pagesCount}',
          style:pw.TextStyle(font:font,fontSize:ReportTheme.caption,color:ReportTheme.muted))),
        if(showTimeZone) pw.Text('Asia/Hebron',textDirection:pw.TextDirection.ltr,
          style:pw.TextStyle(font:font,fontSize:ReportTheme.caption,color:ReportTheme.muted)),
        if(reportNumber.isNotEmpty) ...[pw.SizedBox(width:ReportTheme.s12),
          pw.Text(reportNumber,textDirection:pw.TextDirection.ltr,
            style:pw.TextStyle(font:font,fontSize:ReportTheme.caption,color:ReportTheme.muted))],
      ]),
    ])));

const attendanceSignatureRoles=['مشرف المجموعة','منسق البلدية','منسق مجلس الخدمات'];

/// A non-spanning container keeps all signatures and the manual stamp together.
pw.Widget officialReportSignatures({required pw.Font font,required List<String> roles,
  List<String> names=const [],List<String> dates=const [],bool english=false,bool showStamp=false,
}) => pw.Directionality(textDirection:english ? pw.TextDirection.ltr : pw.TextDirection.rtl,
  child:pw.Container(padding:const pw.EdgeInsets.only(top:ReportTheme.s20,bottom:ReportTheme.s8),
    child:pw.Row(crossAxisAlignment:pw.CrossAxisAlignment.start,children:[
      for(var i=0;i<roles.length;i++) pw.Expanded(child:pw.Padding(
        padding:const pw.EdgeInsets.symmetric(horizontal:ReportTheme.s8),
        child:pw.Column(children:[
          pw.Text(roles[i],textAlign:pw.TextAlign.center,
            style:pw.TextStyle(font:font,fontSize:ReportTheme.caption,color:ReportTheme.ink)),
          pw.SizedBox(height:ReportTheme.s20),
          pw.Container(width:ReportTheme.signatureLineWidth,height:ReportTheme.stroke,color:ReportTheme.rule),
          pw.SizedBox(height:ReportTheme.s8),
          if(i<names.length && names[i].trim().isNotEmpty) pw.Text(names[i],textAlign:pw.TextAlign.center,
            style:pw.TextStyle(font:font,fontSize:ReportTheme.caption,color:ReportTheme.ink)),
          if(i<dates.length && dates[i].trim().isNotEmpty) ...[
            pw.SizedBox(height:ReportTheme.s4),pw.Text(dates[i],textDirection:pw.TextDirection.ltr,
              style:pw.TextStyle(font:font,fontSize:ReportTheme.caption,color:ReportTheme.muted))],
        ]))),
      if(showStamp) pw.Container(width:ReportTheme.stampSize,height:ReportTheme.stampSize,
        alignment:pw.Alignment.center,decoration:pw.BoxDecoration(
          border:pw.Border.all(color:ReportTheme.rule,width:ReportTheme.stroke,style:pw.BorderStyle.dotted),
          borderRadius:pw.BorderRadius.circular(ReportTheme.radius)),
        child:pw.Text(english ? 'Stamp here' : 'مكان الختم',textAlign:pw.TextAlign.center,
          style:pw.TextStyle(font:font,fontSize:ReportTheme.caption,color:ReportTheme.muted))),
    ])));
