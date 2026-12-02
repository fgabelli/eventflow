import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:csv/csv.dart';
import 'package:eventflow/core/constants/app_constants.dart';
import 'package:eventflow/core/models.dart';
import 'package:eventflow/core/theme/app_theme.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

class GuestListSection extends StatefulWidget {
  final String eventId;
  final String orgId;

  const GuestListSection({
    super.key,
    required this.eventId,
    required this.orgId,
  });

  @override
  State<GuestListSection> createState() => _GuestListSectionState();
}

class _GuestListSectionState extends State<GuestListSection> {
  final _searchCtrl = TextEditingController();
  bool _isImporting = false;

  static final _emailRegex = RegExp(r'^[^@\s/]+@[^@\s/]+\.[^@\s/]+$');

  CollectionReference<Map<String, dynamic>> get _guestListRef =>
      FirebaseFirestore.instance
          .collection(Collections.events)
          .doc(widget.eventId)
          .collection('guestList');

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _isValidEmail(String email) =>
      email.isNotEmpty && email.length <= 254 && _emailRegex.hasMatch(email);

  String? _trimOptional(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    return trimmed.length > 80 ? trimmed.substring(0, 80) : trimmed;
  }

  Future<void> _showAddGuestDialog() async {
    final emailCtrl = TextEditingController();
    final firstNameCtrl = TextEditingController();
    final lastNameCtrl = TextEditingController();
    final formKey = GlobalKey<FormState>();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Aggiungi invitato'),
        content: Form(
          key: formKey,
          child: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: emailCtrl,
                  autofocus: true,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                    labelText: 'Email *',
                    hintText: 'nome@esempio.it',
                    prefixIcon: Icon(Icons.email_outlined, size: 18),
                  ),
                  validator: (v) {
                    final normalized = GuestListEntry.normalizeEmail(v ?? '');
                    if (!_isValidEmail(normalized)) {
                      return 'Inserisci un indirizzo email valido';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: firstNameCtrl,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Nome (facoltativo)',
                    prefixIcon: Icon(Icons.person_outline, size: 18),
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: lastNameCtrl,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Cognome (facoltativo)',
                    prefixIcon: Icon(Icons.person_outline, size: 18),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annulla'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState!.validate()) {
                Navigator.pop(ctx, true);
              }
            },
            child: const Text('Aggiungi'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final normalizedEmail = GuestListEntry.normalizeEmail(emailCtrl.text);
    final entry = GuestListEntry(
      email: normalizedEmail,
      firstName: _trimOptional(firstNameCtrl.text),
      lastName: _trimOptional(lastNameCtrl.text),
      addedAt: DateTime.now(),
      orgId: widget.orgId,
    );

    try {
      await _guestListRef.doc(normalizedEmail).set(entry.toFirestore());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$normalizedEmail aggiunto alla lista invitati'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } catch (e) {
      debugPrint('Errore aggiunta invitato: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Impossibile aggiungere l\'invitato. Riprova.'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Future<void> _removeGuest(GuestListEntry entry, bool isRegistered) async {
    try {
      await _guestListRef.doc(entry.email).delete();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isRegistered
                  ? '${entry.email} rimosso dalla lista invitati (l\'iscrizione esistente resta attiva)'
                  : '${entry.email} rimosso dalla lista invitati',
            ),
            backgroundColor: AppColors.textPrimary,
          ),
        );
      }
    } catch (e) {
      debugPrint('Errore rimozione invitato: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Impossibile rimuovere l\'invitato. Riprova.'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Future<void> _importCsv() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv', 'txt'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final bytes = result.files.first.bytes;
      if (bytes == null) return;

      setState(() => _isImporting = true);

      String rawCsv;
      try {
        rawCsv = utf8.decode(bytes);
      } catch (_) {
        rawCsv = latin1.decode(bytes);
      }
      // Strip UTF-8 BOM if present
      if (rawCsv.startsWith('\uFEFF')) {
        rawCsv = rawCsv.substring(1);
      }

      final firstNonEmptyLine = rawCsv
          .split(RegExp(r'\r?\n'))
          .map((l) => l.trim())
          .firstWhere((l) => l.isNotEmpty, orElse: () => '');
      if (firstNonEmptyLine.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Il file CSV è vuoto.'),
              backgroundColor: AppColors.warning,
            ),
          );
        }
        return;
      }

      final semicolonCount = ';'.allMatches(firstNonEmptyLine).length;
      final commaCount = ','.allMatches(firstNonEmptyLine).length;
      final delimiter = semicolonCount > commaCount ? ';' : ',';

      final rows = CsvCodec(fieldDelimiter: delimiter).decoder.convert(rawCsv);
      if (rows.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Il file CSV è vuoto.'),
              backgroundColor: AppColors.warning,
            ),
          );
        }
        return;
      }

      final firstRow = rows.first.map((c) => c.toString().trim().toLowerCase()).toList();
      int emailCol = _findColumn(firstRow, ['email', 'e-mail', 'mail', 'posta elettronica', 'indirizzo email']);
      int firstNameCol = _findColumn(firstRow, ['nome', 'first name', 'firstname', 'first_name', 'name']);
      int lastNameCol = _findColumn(firstRow, ['cognome', 'last name', 'lastname', 'last_name', 'surname']);

      int startIndex = 1;
      if (emailCol < 0) {
        // Fallback: if first row already contains a valid email (no header), use column 0
        final maybeEmail = firstRow.isNotEmpty ? GuestListEntry.normalizeEmail(firstRow[0]) : '';
        if (_isValidEmail(maybeEmail)) {
          emailCol = 0;
          firstNameCol = -1;
          lastNameCol = -1;
          startIndex = 0;
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Colonna "email" non trovata nel file CSV.'),
                backgroundColor: AppColors.error,
              ),
            );
          }
          return;
        }
      }

      final existingSnap = await _guestListRef.get();
      final existingEmails = existingSnap.docs.map((d) => d.id.toLowerCase()).toSet();

      final toInsert = <String, GuestListEntry>{};
      int alreadyPresent = 0;
      int discarded = 0;
      final now = DateTime.now();

      for (int i = startIndex; i < rows.length; i++) {
        final row = rows[i];
        final isEmptyRow = row.every((cell) => cell.toString().trim().isEmpty);
        if (isEmptyRow) {
          discarded++;
          continue;
        }

        if (emailCol >= row.length) {
          discarded++;
          continue;
        }

        final normalizedEmail = GuestListEntry.normalizeEmail(row[emailCol].toString());
        if (!_isValidEmail(normalizedEmail)) {
          discarded++;
          continue;
        }

        if (existingEmails.contains(normalizedEmail) || toInsert.containsKey(normalizedEmail)) {
          alreadyPresent++;
          continue;
        }

        final firstName = (firstNameCol >= 0 && firstNameCol < row.length)
            ? _trimOptional(row[firstNameCol].toString())
            : null;
        final lastName = (lastNameCol >= 0 && lastNameCol < row.length)
            ? _trimOptional(row[lastNameCol].toString())
            : null;

        toInsert[normalizedEmail] = GuestListEntry(
          email: normalizedEmail,
          firstName: firstName,
          lastName: lastName,
          addedAt: now,
          orgId: widget.orgId,
        );
      }

      // Write in batches of 450
      final entries = toInsert.values.toList();
      const chunkSize = 450;
      for (int i = 0; i < entries.length; i += chunkSize) {
        final chunk = entries.sublist(i, i + chunkSize > entries.length ? entries.length : i + chunkSize);
        final batch = FirebaseFirestore.instance.batch();
        for (final entry in chunk) {
          batch.set(_guestListRef.doc(entry.email), entry.toFirestore());
        }
        await batch.commit();
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${entries.length} aggiunti, $alreadyPresent già presenti, $discarded scartati'),
            backgroundColor: AppColors.success,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      debugPrint('Errore import CSV lista invitati: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Impossibile importare il file CSV. Verifica il formato e riprova.'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  int _findColumn(List<String> header, List<String> candidates) {
    for (int i = 0; i < header.length; i++) {
      final h = header[i].trim().toLowerCase();
      if (candidates.contains(h)) return i;
    }
    return -1;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _guestListRef.orderBy('addedAt', descending: true).snapshots(),
        builder: (context, guestSnap) {
          return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: FirebaseFirestore.instance
                .collection(Collections.attendees)
                .where('eventId', isEqualTo: widget.eventId)
                .where('orgId', isEqualTo: widget.orgId)
                .snapshots(),
            builder: (context, attendeeSnap) {
              final guests = guestSnap.data?.docs
                      .map((d) => GuestListEntry.fromFirestore(d))
                      .toList() ??
                  [];
              final registeredEmails = (attendeeSnap.data?.docs ?? [])
                  .map((d) => GuestListEntry.normalizeEmail((d.data()['email'] as String?) ?? ''))
                  .where((e) => e.isNotEmpty)
                  .toSet();

              final registeredGuestsCount = guests
                  .where((g) => registeredEmails.contains(GuestListEntry.normalizeEmail(g.email)))
                  .length;

              final query = _searchCtrl.text.trim().toLowerCase();
              final filteredGuests = query.isEmpty
                  ? guests
                  : guests.where((g) {
                      return g.email.toLowerCase().contains(query) ||
                          (g.firstName?.toLowerCase().contains(query) ?? false) ||
                          (g.lastName?.toLowerCase().contains(query) ?? false);
                    }).toList();

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.lock_person_outlined, size: 18, color: AppColors.primary),
                          const SizedBox(width: 8),
                          Text(
                            'Lista invitati',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(width: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              'Invitati: ${guests.length}, iscritti: $registeredGuestsCount',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _isImporting ? null : _importCsv,
                            icon: _isImporting
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.upload_file_rounded, size: 16),
                            label: const Text('Importa CSV'),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: _showAddGuestDialog,
                            icon: const Icon(Icons.person_add_alt_1_rounded, size: 16),
                            label: const Text('Aggiungi'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: 'Cerca invitati per email o nome...',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      isDense: true,
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 16),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {});
                              },
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 12),

                  if (guestSnap.connectionState == ConnectionState.waiting && guests.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (guests.isEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'Nessun invitato caricato. Importa un file CSV (colonna "email", opzionali "nome" e "cognome") oppure aggiungi un\'email manualmente.',
                        style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                      ),
                    )
                  else if (filteredGuests.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'Nessun invitato corrisponde alla ricerca.',
                        style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: filteredGuests.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (ctx, idx) {
                          final entry = filteredGuests[idx];
                          final isRegistered = registeredEmails
                              .contains(GuestListEntry.normalizeEmail(entry.email));
                          final name = entry.fullName;

                          return ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    entry.email,
                                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (isRegistered) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: AppColors.success.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text(
                                      'Iscritto',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.success,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            subtitle: name.isNotEmpty
                                ? Text(name, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary))
                                : null,
                            trailing: IconButton(
                              icon: const Icon(Icons.delete_outline, size: 18, color: AppColors.error),
                              tooltip: 'Rimuovi dalla lista invitati',
                              onPressed: () => _removeGuest(entry, isRegistered),
                            ),
                          );
                        },
                      ),
                    ),

                  const SizedBox(height: 10),
                  const Text(
                    'Nota: rimuovere un invitato già iscritto non annulla la sua iscrizione. Per annullarla ed invalidare il QR, elimina l\'iscritto dalla sezione Partecipanti.',
                    style: TextStyle(fontSize: 11, color: AppColors.textTertiary),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
