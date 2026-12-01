import 'dart:convert';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:eventflow/core/constants/app_constants.dart';
import 'package:eventflow/core/models.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

/// Shared helper for exporting attendee lists to CSV.
class AttendeeCsvExportService {
  AttendeeCsvExportService._();

  /// Fetches all attendees for [event] (filtered by `eventId` and `orgId`),
  /// formats them as CSV, and triggers a browser download on web.
  ///
  /// Returns the number of exported attendees (0 when none exist).
  static Future<int> exportEventAttendees(EventModel event) async {
    final snapshot = await FirebaseFirestore.instance
        .collection(Collections.attendees)
        .where('eventId', isEqualTo: event.id)
        .where('orgId', isEqualTo: event.orgId)
        .get();

    final attendees = snapshot.docs.map((d) => Attendee.fromFirestore(d)).toList();
    if (attendees.isEmpty) return 0;

    final customKeys = <String>{};
    for (final a in attendees) {
      customKeys.addAll(a.customData.keys);
    }
    final sortedCustomKeys = customKeys.toList()..sort();

    final fieldLabelMap = <String, String>{};
    for (final cf in event.customFields) {
      fieldLabelMap[cf.id] = cf.label;
    }

    final header = [
      'First Name', 'Last Name', 'Email', 'Phone',
      'Category', 'Status', 'Check-in Status', 'Check-in Time',
      'Time Slot', 'Registered At',
      'Privacy Policy Accepted', 'Marketing Consent', 'Photo/Video Release',
      ...sortedCustomKeys.map((k) => fieldLabelMap[k] ?? k),
    ];

    final rows = <List<String>>[header];
    for (final a in attendees) {
      String slotLabel = '';
      if (a.timeSlotId != null) {
        final slot = event.timeSlots.where((s) => s.id == a.timeSlotId).firstOrNull;
        slotLabel = slot != null ? '${slot.label} (${slot.startTime}-${slot.endTime})' : a.timeSlotId!;
      }

      rows.add([
        a.firstName,
        a.lastName,
        a.email,
        a.phone ?? '',
        a.category,
        a.status.name,
        a.checkInStatus.name,
        a.checkInTime != null
            ? '${a.checkInTime!.day}/${a.checkInTime!.month}/${a.checkInTime!.year} ${a.checkInTime!.hour.toString().padLeft(2, '0')}:${a.checkInTime!.minute.toString().padLeft(2, '0')}'
            : '',
        slotLabel,
        '${a.registeredAt.day}/${a.registeredAt.month}/${a.registeredAt.year} ${a.registeredAt.hour.toString().padLeft(2, '0')}:${a.registeredAt.minute.toString().padLeft(2, '0')}',
        a.privacyAccepted ? 'Sì' : 'No',
        !a.marketingConsentShown ? '' : (a.marketingConsent ? 'Sì' : 'No'),
        a.photoConsent == null ? '' : (a.photoConsent! ? 'Sì' : 'No'),
        ...sortedCustomKeys.map((k) {
          final v = a.customData[k];
          if (v is bool) return v ? 'Sì' : 'No';
          return v?.toString() ?? '';
        }),
      ]);
    }

    final csvString = CsvCodec().encoder.convert(rows);
    if (kIsWeb) {
      downloadWebFile(csvString, '${event.title.replaceAll(' ', '_')}_attendees.csv');
    }
    return attendees.length;
  }

  /// Triggers a CSV file download in web browsers.
  static void downloadWebFile(String content, String fileName) {
    if (!kIsWeb) return;
    final bytes = utf8.encode(content);
    final blob = html.Blob([bytes], 'text/csv;charset=utf-8');
    final url = html.Url.createObjectUrlFromBlob(blob);
    html.AnchorElement(href: url)
      ..setAttribute('download', fileName)
      ..click();
    html.Url.revokeObjectUrl(url);
  }
}
