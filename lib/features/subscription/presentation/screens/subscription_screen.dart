import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:intl/intl.dart';
import 'package:eventflow/core/theme/app_theme.dart';
import 'package:eventflow/core/l10n/app_localizations.dart';
import 'package:eventflow/core/constants/app_constants.dart';
import 'package:eventflow/core/models.dart';
import 'package:eventflow/features/auth/presentation/providers/auth_providers.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

class SubscriptionScreen extends ConsumerStatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  ConsumerState<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends ConsumerState<SubscriptionScreen> {
  bool _isYearly = true;
  bool _isLoading = false;
  bool _isPortalLoading = false;

  SubscriptionPlan get _currentPlan {
    final org = ref.watch(currentOrgProvider).value;
    return org?.plan ?? SubscriptionPlan.free;
  }

  Future<void> _handleOpenPortal() async {
    final org = ref.read(currentOrgProvider).value;
    if (org == null) return;

    setState(() => _isPortalLoading = true);
    try {
      final callable = FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable('createPortalSession');
      final result = await callable.call({'orgId': org.id});
      final url = result.data?['url'] as String?;

      if (url == null || url.isEmpty) {
        throw Exception('URL portale non disponibile');
      }

      if (kIsWeb) {
        await launchUrl(Uri.parse(url), webOnlyWindowName: '_self');
      } else {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      }
    } on FirebaseFunctionsException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message ?? 'Errore nell\'apertura del portale'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${AppLocalizations.of(context)['error_generic_short']}: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isPortalLoading = false);
    }
  }

  Future<void> _handleSubscribe(SubscriptionPlan plan) async {
    final org = ref.read(currentOrgProvider).value;
    if (org == null) return;

    final isTrialForThisPlan = org.isManualTrial && plan == org.plan;
    if (plan == _currentPlan && !isTrialForThisPlan) return;

    setState(() => _isLoading = true);

    try {
      final user = ref.read(appUserProvider).value;
      if (user == null) return;

      final priceId = _isYearly
          ? _getYearlyPriceId(plan)
          : _getMonthlyPriceId(plan);

      final successUrl = '${Uri.base.origin}/settings?session_id={CHECKOUT_SESSION_ID}';
      final cancelUrl = '${Uri.base.origin}/subscription';

      // 1. Try direct HTTPS Cloud Function endpoint first (immediate response)
      bool launched = false;
      try {
        final response = await http.post(
          Uri.parse('https://us-central1-eventflow-3541b.cloudfunctions.net/createSubscriptionCheckout'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'orgId': org.id,
            'userId': user.id,
            'email': user.email,
            'priceId': priceId,
            'plan': plan.name,
            'billingCycle': _isYearly ? 'yearly' : 'monthly',
            'successUrl': successUrl,
            'cancelUrl': cancelUrl,
          }),
        );

        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          if (data['url'] != null) {
            if (kIsWeb) {
              await launchUrl(Uri.parse(data['url']), webOnlyWindowName: '_self');
              launched = true;
              return;
            } else {
              final ok = await launchUrl(
                Uri.parse(data['url']),
                mode: LaunchMode.externalApplication,
              );
              if (ok) {
                launched = true;
                if (mounted) setState(() => _isLoading = false);
                return;
              }
            }
          }
        }
      } catch (_) {
        // Fallback to Firestore trigger mechanism
      }

      // 2. Fallback: Create Stripe Checkout session via Firestore collection
      if (!launched) {
        final docRef = await FirebaseFirestore.instance
            .collection('stripe_checkout_sessions')
            .add({
          'orgId': org.id,
          'userId': user.id,
          'email': user.email,
          'priceId': priceId,
          'plan': plan.name,
          'billingCycle': _isYearly ? 'yearly' : 'monthly',
          'successUrl': successUrl,
          'cancelUrl': cancelUrl,
          'createdAt': FieldValue.serverTimestamp(),
          'status': 'pending',
        });

        // Listen for the checkout URL created by Cloud Function
        docRef.snapshots().listen((snap) {
          final data = snap.data();
          if (data != null && data['url'] != null) {
            if (kIsWeb) {
              launchUrl(Uri.parse(data['url']), webOnlyWindowName: '_self');
            } else {
              launchUrl(Uri.parse(data['url']), mode: LaunchMode.externalApplication);
            }
            if (mounted) setState(() => _isLoading = false);
          }
          if (data != null && data['error'] != null) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('${AppLocalizations.of(context)['error_generic_short']}: ${data['error']}'), backgroundColor: AppColors.error),
              );
              setState(() => _isLoading = false);
            }
          }
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${AppLocalizations.of(context)['error_generic_short']}: $e'), backgroundColor: AppColors.error),
        );
        setState(() => _isLoading = false);
      }
    }
  }

  String _getMonthlyPriceId(SubscriptionPlan plan) {
    switch (plan) {
      case SubscriptionPlan.pro:
        return 'price_1UNsQNExatX4plzR93aLmSUm';
      case SubscriptionPlan.business:
        return 'price_1UNsQOExatX4plzR1BTZSzOJ';
      default:
        return '';
    }
  }

  String _getYearlyPriceId(SubscriptionPlan plan) {
    switch (plan) {
      case SubscriptionPlan.pro:
        return 'price_1UOwviExatX4plzRVILZifj1';
      case SubscriptionPlan.business:
        return 'price_1UOwvjExatX4plzRlr6DiEJe';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width <= 800;
    final org = ref.watch(currentOrgProvider).value;
    final role = ref.watch(currentRoleProvider).value;
    final isAdminOrOwner = role == OrgRole.owner || role == OrgRole.admin;
    final showManagementSection = org != null &&
        (org.subscriptionCancelAt != null ||
            (isAdminOrOwner && org.hasManageableSubscription));

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: isMobile
          ? AppBar(
              leading: IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.canPop(context) ? context.pop() : context.go('/settings'),
              ),
              backgroundColor: AppColors.surface,
              elevation: 0,
            )
          : null,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          children: [
            // Header
            _buildHeader(),
            const SizedBox(height: 24),

            if (showManagementSection) ...[
              _buildSubscriptionManagementSection(org, isAdminOrOwner),
              const SizedBox(height: 24),
            ],

            // Billing toggle
            _buildBillingToggle(),
            const SizedBox(height: 40),

            // Plans
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth > 900) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _buildPlanCard(SubscriptionPlan.free)),
                      const SizedBox(width: 20),
                      Expanded(child: _buildPlanCard(SubscriptionPlan.pro, highlighted: true)),
                      const SizedBox(width: 20),
                      Expanded(child: _buildPlanCard(SubscriptionPlan.business)),
                    ],
                  );
                }
                return Column(
                  children: [
                    _buildPlanCard(SubscriptionPlan.free),
                    const SizedBox(height: 20),
                    _buildPlanCard(SubscriptionPlan.pro, highlighted: true),
                    const SizedBox(height: 20),
                    _buildPlanCard(SubscriptionPlan.business),
                  ],
                );
              },
            ),
            const SizedBox(height: 48),

            // FAQ
            _buildFAQ(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.bottleGreen,
            borderRadius: BorderRadius.circular(20),
          ),
           child: const Text(
            '💎 PREZZI',
            style: TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 2,
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'Scegli il piano perfetto\nper i tuoi eventi',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 32,
            fontWeight: FontWeight.w800,
            color: AppColors.textPrimary,
            height: 1.2,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Inizia gratis, scala quando cresci',
          style: TextStyle(
            fontSize: 16,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildSubscriptionManagementSection(
    Organization org,
    bool isAdminOrOwner,
  ) {
    final cancelAt = org.subscriptionCancelAt;
    final formattedCancelDate =
        cancelAt != null ? DateFormat('dd/MM/yyyy').format(cancelAt) : null;
    final canManagePortal = isAdminOrOwner && org.hasManageableSubscription;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760),
      child: Column(
        children: [
          if (formattedCancelDate != null)
            Container(
              width: double.infinity,
              margin: EdgeInsets.only(bottom: canManagePortal ? 12 : 0),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppColors.warning.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    color: AppColors.warning,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Il piano ${org.plan.label} resta attivo fino al $formattedCancelDate, poi passa a Free. Eventi e dati restano disponibili.',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textPrimary,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (canManagePortal)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                runSpacing: 12,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Abbonamento ${org.plan.label}',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'Cambio carta, fatture, disdetta',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  OutlinedButton.icon(
                    onPressed: _isPortalLoading ? null : _handleOpenPortal,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: _isPortalLoading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.credit_card_rounded, size: 18),
                    label: const Text(
                      'Gestisci abbonamento',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBillingToggle() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildToggleButton('Mensile', !_isYearly, () => setState(() => _isYearly = false)),
          _buildToggleButton('Annuale  -28%', _isYearly, () => setState(() => _isYearly = true)),
        ],
      ),
    );
  }

  Widget _buildToggleButton(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? AppColors.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : AppColors.textSecondary,
            fontWeight: FontWeight.w600,
            fontSize: 14,
          ),
        ),
      ),
    );
  }

  Widget _buildPlanCard(SubscriptionPlan plan, {bool highlighted = false}) {
    final org = ref.watch(currentOrgProvider).value;
    final isManualTrialPlan = org != null && org.isManualTrial && plan == org.plan;
    final isCurrent = plan == _currentPlan && !isManualTrialPlan;
    final price = _isYearly ? plan.yearlyPrice : plan.monthlyPrice;
    final monthlyEquiv = _isYearly && plan.yearlyPrice > 0
        ? (plan.yearlyPrice / 12).round()
        : plan.monthlyPrice;
    final trialDateStr = isManualTrialPlan && org.trialEndsAt != null
        ? DateFormat('dd/MM/yyyy').format(org.trialEndsAt!)
        : null;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: highlighted ? AppColors.primary : (isCurrent ? AppColors.success : AppColors.border),
          width: highlighted || isCurrent || isManualTrialPlan ? 2 : 1,
        ),
        boxShadow: highlighted
            ? [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.15),
                  blurRadius: 30,
                  offset: const Offset(0, 10),
                ),
              ]
            : [],
      ),
      child: Column(
        children: [
          // Popular badge
          if (highlighted)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: const BoxDecoration(
                color: AppColors.bottleGreen,
                borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
              ),
              child: const Text(
                '⭐ PIÙ POPOLARE',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.5,
                ),
              ),
            ),

          Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Plan name + badge
                Row(
                  children: [
                    Text(
                      plan.label,
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (isCurrent) ...[
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.success.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'ATTUALE',
                          style: TextStyle(
                            color: AppColors.success,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ] else if (isManualTrialPlan) ...[
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppColors.warning.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'IN PROVA',
                          style: TextStyle(
                            color: AppColors.warning,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  _getPlanDescription(plan),
                  style: TextStyle(
                    fontSize: 14,
                    color: AppColors.textSecondary,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 20),

                // Price
                if (plan.isFree)
                  const Text(
                    'Gratis',
                    style: TextStyle(
                      fontSize: 36,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                    ),
                  )
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '€$monthlyEquiv',
                        style: const TextStyle(
                          fontSize: 36,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.only(bottom: 6),
                        child: Text(
                          '/mese',
                          style: TextStyle(
                            fontSize: 14,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                if (_isYearly && plan.isPaid)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '€$price fatturato annualmente',
                      style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
                    ),
                  ),
                if (isManualTrialPlan)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      trialDateStr != null
                          ? 'In prova fino al $trialDateStr'
                          : 'Piano in prova',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.warning,
                      ),
                    ),
                  ),
                const SizedBox(height: 24),

                // CTA Button
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: isCurrent
                      ? OutlinedButton(
                          onPressed: null,
                          style: OutlinedButton.styleFrom(
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Text('Piano attuale'),
                        )
                      : plan.isFree
                          ? OutlinedButton(
                              onPressed: null,
                              style: OutlinedButton.styleFrom(
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                              child: const Text('Incluso'),
                            )
                          : ElevatedButton(
                              onPressed: _isLoading ? null : () => _handleSubscribe(plan),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: highlighted ? AppColors.primary : AppColors.textPrimary,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                elevation: 0,
                              ),
                              child: _isLoading
                                  ? const SizedBox(
                                      height: 20,
                                      width: 20,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                    )
                                  : Text(
                                      isManualTrialPlan
                                          ? 'Attiva ${plan.label}'
                                          : (_currentPlan.index < plan.index ? 'Aggiorna a ${plan.label}' : 'Cambia piano'),
                                      style: const TextStyle(fontWeight: FontWeight.w600),
                                    ),
                            ),
                ),
                const SizedBox(height: 24),

                // Divider
                const Divider(),
                const SizedBox(height: 16),

                // Features list
                ..._getPlanFeatures(plan).map((f) => _buildFeatureRow(f)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFeatureRow(_Feature feature) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: feature.included
                  ? AppColors.success.withValues(alpha: 0.1)
                  : AppColors.textTertiary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              feature.included ? Icons.check_rounded : Icons.close_rounded,
              size: 14,
              color: feature.included ? AppColors.success : AppColors.textTertiary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              feature.label,
              style: TextStyle(
                fontSize: 13,
                color: feature.included ? AppColors.textPrimary : AppColors.textTertiary,
                fontWeight: feature.included ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _getPlanDescription(SubscriptionPlan plan) {
    switch (plan) {
      case SubscriptionPlan.free:
        return 'Perfetto per iniziare e provare la piattaforma';
      case SubscriptionPlan.pro:
        return 'Per organizzatori che gestiscono eventi regolarmente';
      case SubscriptionPlan.business:
        return 'Per aziende e agenzie con esigenze professionali';
    }
  }

  List<_Feature> _getPlanFeatures(SubscriptionPlan plan) {
    switch (plan) {
      case SubscriptionPlan.free:
        return [
          _Feature('1 evento attivo', true),
          _Feature('Fino a 50 partecipanti', true),
          _Feature('Check-in via smartphone', true),
          _Feature('Email di conferma automatica', true),
          _Feature('Eventi online (Zoom/Meet)', true),
          _Feature('Supporto base', true),
          _Feature('Pagamenti con Stripe', false),
          _Feature('Biglietto PDF e Wallet', false),
          _Feature('Esportazione Badge PDF A4', false),
          _Feature('Notifiche real-time', false),
          _Feature('Importazione da CSV', false),
          _Feature('Stampa termica Zero-Tap', false),
        ];
      case SubscriptionPlan.pro:
        return [
          _Feature('10 eventi attivi', true),
          _Feature('Fino a 500 partecipanti', true),
          _Feature('Check-in via smartphone', true),
          _Feature('Email di conferma automatica', true),
          _Feature('Eventi online (Zoom/Meet)', true),
          _Feature('Supporto base', true),
          _Feature('Pagamenti con Stripe', true),
          _Feature('Biglietto PDF e Wallet', true),
          _Feature('Esportazione Badge PDF A4', true),
          _Feature('Notifiche real-time', true),
          _Feature('Importazione da CSV', true),
          _Feature('Stampa termica Zero-Tap', false),
        ];
      case SubscriptionPlan.business:
        return [
          _Feature('Eventi illimitati', true),
          _Feature('Partecipanti illimitati', true),
          _Feature('Check-in via smartphone', true),
          _Feature('Email di conferma automatica', true),
          _Feature('Eventi online (Zoom/Meet)', true),
          _Feature('Supporto base', true),
          _Feature('Pagamenti con Stripe', true),
          _Feature('Biglietto PDF e Wallet', true),
          _Feature('Esportazione Badge PDF A4', true),
          _Feature('Notifiche real-time', true),
          _Feature('Importazione da CSV', true),
          _Feature('Stampa termica Zero-Tap', true),
        ];
    }
  }

  Widget _buildFAQ() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 700),
      child: Column(
        children: [
          const Text(
            'Domande frequenti',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 24),
          _buildFAQItem(
            'Posso cambiare piano in qualsiasi momento?',
            'Sì, puoi aggiornare o declassare il tuo piano in qualsiasi momento. Le modifiche saranno effettive immediatamente.',
          ),
          _buildFAQItem(
            'Cosa succede quando scade il mio abbonamento?',
            'Il tuo account tornerà automaticamente al piano FREE. I tuoi dati saranno conservati, ma le funzionalità premium saranno disabilitate.',
          ),
          _buildFAQItem(
            'Quali metodi di pagamento accettate?',
            'Accettiamo tutte le principali carte di credito/debito (Visa, Mastercard, American Express) tramite Stripe, il processore di pagamenti più sicuro al mondo.',
          ),
          _buildFAQItem(
            'Posso richiedere un rimborso?',
            'Sì, offriamo un rimborso completo entro 14 giorni dall\'acquisto se non sei soddisfatto del servizio.',
          ),
        ],
      ),
    );
  }

  Widget _buildFAQItem(String question, String answer) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        shape: const Border(),
        title: Text(
          question,
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            color: AppColors.textPrimary,
          ),
        ),
        children: [
          Text(
            answer,
            style: TextStyle(
              fontSize: 13,
              color: AppColors.textSecondary,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _Feature {
  final String label;
  final bool included;
  const _Feature(this.label, this.included);
}
