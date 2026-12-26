import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:path_provider/path_provider.dart';
import 'web_download_helper.dart';

class ReportService {
  /// Generate and preview a PDF report
  static Future<void> generatePDFReport({
    required String title,
    required String subtitle,
    required List<String> headers,
    required List<List<dynamic>> data,
  }) async {
    final pdf = pw.Document();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(40),
        build: (pw.Context context) {
          return [
            pw.Header(
              level: 0,
              decoration: const pw.BoxDecoration(
                border: pw.Border(bottom: pw.BorderSide(color: PdfColors.blue900, width: 2)),
              ),
              padding: const pw.EdgeInsets.only(bottom: 10),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('NotifyED', style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900)),
                      pw.SizedBox(height: 4),
                      pw.Text('Official Generated Report', style: pw.TextStyle(fontSize: 12, color: PdfColors.grey700)),
                    ]
                  ),
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text(title, style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
                      pw.SizedBox(height: 4),
                      pw.Text(subtitle, style: const pw.TextStyle(fontSize: 12)),
                    ]
                  )
                ]
              )
            ),
            pw.SizedBox(height: 20),
            pw.TableHelper.fromTextArray(
              headers: headers,
              data: data,
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white, fontSize: 11),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.blue800),
              cellStyle: const pw.TextStyle(fontSize: 10),
              cellPadding: const pw.EdgeInsets.symmetric(vertical: 8, horizontal: 10),
              cellAlignments: {
                for (var i = 0; i < headers.length; i++) i: pw.Alignment.centerLeft,
              },
            ),
            pw.SizedBox(height: 30),
            pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.Text('Generated on: ${DateTime.now().toString().split('.')[0]}', style: pw.TextStyle(fontSize: 10, color: PdfColors.grey600, fontStyle: pw.FontStyle.italic)),
            ),
          ];
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => pdf.save(),
      name: '${title.replaceAll(' ', '_')}.pdf',
    );
  }

  /// Generates an official DepEd SF9 / Form 138 Learner's Progress Report Card PDF.
  ///
  /// Each entry in [subjects] may include:
  /// `subjectName`, `term1`, `term2`, `term3`, `finalRating`, `remarks`.
  static Future<void> generateSF9ReportCardPDF({
    required String studentName,
    required String studentId,
    required String gradeLevel,
    required String section,
    required String schoolYear,
    required List<Map<String, dynamic>> subjects,
    required double overallAverage,
    required Map<String, int> attendanceSummary,
    String schoolName = 'NotifyED Academic Institution',
    String adviserName = '',
  }) async {
    final pdf = pw.Document();
    final present = attendanceSummary['present'] ?? 0;
    final late = attendanceSummary['late'] ?? 0;
    final absent = attendanceSummary['absent'] ?? 0;
    final totalDays = present + late + absent;
    final attendanceRate = totalDays > 0 ? (((present + late) / totalDays) * 100) : 0.0;

    String fmtGrade(dynamic val) {
      if (val is num && val > 0) return val.toStringAsFixed(0);
      if (val is String && val.trim().isNotEmpty) return val.trim();
      return '-';
    }

    String describeRemark(double grade) {
      if (grade <= 0) return '-';
      return grade >= 75.0 ? 'Passed' : 'Did Not Meet Expectations';
    }

    final tableRows = subjects.map((s) {
      final finalNum = (s['finalRating'] as num?)?.toDouble() ?? 0.0;
      final remark = (s['remarks']?.toString().trim().isNotEmpty == true)
          ? s['remarks'].toString()
          : describeRemark(finalNum);
      return [
        s['subjectName']?.toString() ?? 'Subject',
        fmtGrade(s['term1']),
        fmtGrade(s['term2']),
        fmtGrade(s['term3']),
        fmtGrade(finalNum),
        remark,
      ];
    }).toList();

    if (tableRows.isEmpty) {
      tableRows.add(['No recorded subjects', '-', '-', '-', '-', '-']);
    }

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        build: (pw.Context context) {
          return [
            // School Header
            pw.Container(
              padding: const pw.EdgeInsets.only(bottom: 12),
              decoration: const pw.BoxDecoration(
                border: pw.Border(bottom: pw.BorderSide(color: PdfColors.blue900, width: 2)),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                children: [
                  pw.Text(
                    schoolName.toUpperCase(),
                    style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900),
                    textAlign: pw.TextAlign.center,
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    "LEARNER'S PROGRESS REPORT CARD (SF9 / FORM 138)",
                    style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold, color: PdfColors.grey800),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    'School Year: $schoolYear',
                    style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 16),

            // Learner Info Box
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                color: PdfColors.blue50,
                borderRadius: pw.BorderRadius.circular(6),
                border: pw.Border.all(color: PdfColors.blue200, width: 0.8),
              ),
              child: pw.Column(
                children: [
                  pw.Row(
                    children: [
                      pw.Expanded(
                        flex: 2,
                        child: pw.RichText(
                          text: pw.TextSpan(
                            style: const pw.TextStyle(fontSize: 10, color: PdfColors.black),
                            children: [
                              pw.TextSpan(text: 'Learner Name: ', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                              pw.TextSpan(text: studentName),
                            ],
                          ),
                        ),
                      ),
                      pw.Expanded(
                        child: pw.RichText(
                          text: pw.TextSpan(
                            style: const pw.TextStyle(fontSize: 10, color: PdfColors.black),
                            children: [
                              pw.TextSpan(text: 'LRN / ID: ', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                              pw.TextSpan(text: studentId.isNotEmpty ? studentId : 'N/A'),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  pw.SizedBox(height: 6),
                  pw.Row(
                    children: [
                      pw.Expanded(
                        flex: 2,
                        child: pw.RichText(
                          text: pw.TextSpan(
                            style: const pw.TextStyle(fontSize: 10, color: PdfColors.black),
                            children: [
                              pw.TextSpan(text: 'Grade & Section: ', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                              pw.TextSpan(text: '$gradeLevel${section.isNotEmpty ? ' - $section' : ''}'),
                            ],
                          ),
                        ),
                      ),
                      pw.Expanded(
                        child: pw.RichText(
                          text: pw.TextSpan(
                            style: const pw.TextStyle(fontSize: 10, color: PdfColors.black),
                            children: [
                              pw.TextSpan(text: 'School Year: ', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                              pw.TextSpan(text: schoolYear),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 18),

            // Academic Progress Table
            pw.Text(
              'REPORT ON LEARNING PROGRESS AND ACHIEVEMENT',
              style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900),
            ),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              headers: ['Learning Area', '1st Term', '2nd Term', '3rd Term', 'Final Rating', 'Remarks'],
              data: tableRows,
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.6),
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white, fontSize: 9.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.blue900),
              cellStyle: const pw.TextStyle(fontSize: 9.5),
              cellPadding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
              columnWidths: {
                0: const pw.FlexColumnWidth(2.6),
                1: const pw.FlexColumnWidth(0.9),
                2: const pw.FlexColumnWidth(0.9),
                3: const pw.FlexColumnWidth(0.9),
                4: const pw.FlexColumnWidth(1.0),
                5: const pw.FlexColumnWidth(1.6),
              },
              cellAlignments: {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.center,
                2: pw.Alignment.center,
                3: pw.Alignment.center,
                4: pw.Alignment.center,
                5: pw.Alignment.center,
              },
            ),
            pw.Container(
              decoration: pw.BoxDecoration(
                color: PdfColors.grey200,
                border: pw.Border.all(color: PdfColors.grey400, width: 0.6),
              ),
              padding: const pw.EdgeInsets.symmetric(vertical: 7, horizontal: 8),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('GENERAL AVERAGE', style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                  pw.Text(
                    overallAverage > 0 ? overallAverage.toStringAsFixed(1) : 'N/A',
                    style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900),
                  ),
                  pw.Text(
                    describeRemark(overallAverage),
                    style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 18),

            // Attendance Summary
            pw.Text(
              'REPORT ON ATTENDANCE',
              style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: PdfColors.blue900),
            ),
            pw.SizedBox(height: 6),
            pw.TableHelper.fromTextArray(
              headers: ['Present', 'Late', 'Absent', 'Total Logged Days', 'Attendance Rate'],
              data: [
                [
                  '$present',
                  '$late',
                  '$absent',
                  '$totalDays',
                  totalDays > 0 ? '${attendanceRate.toStringAsFixed(1)}%' : 'N/A',
                ],
              ],
              border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.6),
              headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: PdfColors.white, fontSize: 9.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey700),
              cellStyle: const pw.TextStyle(fontSize: 10),
              cellAlignment: pw.Alignment.center,
              cellPadding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 8),
            ),
            pw.SizedBox(height: 16),

            // Grading Scale Legend
            pw.Container(
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey300, width: 0.6),
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('DESCRIBING ACHIEVEMENT (DepEd Grading Scale)', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: PdfColors.grey800)),
                  pw.SizedBox(height: 4),
                  pw.Text('90–100: Outstanding (Passed)   |   85–89: Very Satisfactory (Passed)   |   80–84: Satisfactory (Passed)', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
                  pw.Text('75–79: Fairly Satisfactory (Passed)   |   Below 75: Did Not Meet Expectations (Failed)', style: const pw.TextStyle(fontSize: 8.5, color: PdfColors.grey700)),
                ],
              ),
            ),
            pw.SizedBox(height: 36),

            // Signatures
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                _buildSignatureBlock(adviserName.isNotEmpty ? adviserName : 'Class Adviser', 'Class Adviser'),
                _buildSignatureBlock('School Principal', 'School Principal'),
                _buildSignatureBlock('Parent / Guardian', 'Parent / Guardian'),
              ],
            ),
            pw.SizedBox(height: 18),
            pw.Align(
              alignment: pw.Alignment.centerRight,
              child: pw.Text(
                'Generated via NotifyED on ${DateTime.now().toString().split('.')[0]}',
                style: pw.TextStyle(fontSize: 8.5, color: PdfColors.grey600, fontStyle: pw.FontStyle.italic),
              ),
            ),
          ];
        },
      ),
    );

    final safeId = studentId.trim().isNotEmpty ? studentId.trim().replaceAll(RegExp(r'[^A-Za-z0-9\-]'), '') : 'Learner';
    final safeYear = schoolYear.replaceAll(RegExp(r'[^A-Za-z0-9\-]'), '_');
    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => pdf.save(),
      name: 'SF9_${safeId}_$safeYear.pdf',
    );
  }

  static pw.Widget _buildSignatureBlock(String lineLabel, String roleTitle) {
    return pw.SizedBox(
      width: 150,
      child: pw.Column(
        children: [
          pw.Container(height: 24),
          pw.Divider(color: PdfColors.grey700, thickness: 0.8),
          pw.SizedBox(height: 2),
          pw.Text(lineLabel, style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
          pw.Text(roleTitle, style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
        ],
      ),
    );
  }

  /// Generate and save a CSV report (returns file path, or null if failed)
  static Future<String?> generateCSVReport({
    required String title,
    required String subtitle,
    required List<String> headers,
    required List<List<dynamic>> data,
  }) async {
    try {
      List<List<dynamic>> csvData = [
        ['NotifyED - OFFICIAL REPORT'],
        ['Report:', title],
        ['Details:', subtitle],
        ['Generated on:', DateTime.now().toString().split('.')[0]],
        [], // Empty row for spacing
        headers,
        ...data,
      ];

      String escapeCsv(dynamic item) {
        String text = item.toString();
        if (text.contains(',') || text.contains('"') || text.contains('\n')) {
          return '"${text.replaceAll('"', '""')}"';
        }
        return text;
      }
      String csvString = csvData.map((row) => row.map(escapeCsv).join(',')).join('\n');
      final filename = '${title.replaceAll(' ', '_')}_${DateTime.now().millisecondsSinceEpoch}.csv';

      if (kIsWeb) {
        downloadWebFile(Uint8List.fromList(utf8.encode(csvString)), filename);
        return filename;
      }

      final directory = await getApplicationDocumentsDirectory();
      final path = '${directory.path}/$filename';
      final file = File(path);
      await file.writeAsString(csvString);
      return path;
    } catch (e) {
      debugPrint('Error generating CSV: $e');
      return null;
    }
  }
}
