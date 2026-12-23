/// The plans screen: the plan the user is on and the tiers for sale (by the
/// month or the year). Paying is done on the website, not here: the button
/// opens the website's pay page in the phone's browser (with a one-time code
/// so the user need not sign in again), and this screen keeps asking the
/// server until the plan changes. M-Pesa, cards and discount codes all
/// live on the website. Someone without an account is asked to create one
/// first: a plan belongs to an account.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:material_ui/material_ui.dart';

import '../services/account.dart';
import '../services/billing.dart';
import '../services/entitlements.dart';
import '../services/system_bridge.dart';
import '../theme/app_theme.dart';
import '../widgets/app_widgets.dart';
import '../widgets/lock_prompt.dart';

/// Opens the plans screen. Finishes when the user comes back from it.
Future<void> showUpgrade(BuildContext context) => Navigator.push(
  context,
  MaterialPageRoute<void>(builder: (_) => const UpgradeScreen()),
);

class UpgradeScreen extends StatefulWidget {
  const UpgradeScreen({super.key});

  /// Opens an address in the browser and says whether it could. Tests
  /// replace it, because there is no browser to open there.
  @visibleForTesting
  static Future<bool> Function(String url)? openWebsite;

  /// How often the server is asked whether the plan changed while the user
  /// pays on the website, and for how long before the screen stops asking
  /// by itself (it asks again when the app comes back to the front).
  @visibleForTesting
  static Duration pollEvery = const Duration(seconds: 5);
  @visibleForTesting
  static Duration pollFor = const Duration(minutes: 10);

  @override
  State<UpgradeScreen> createState() => _UpgradeScreenState();
}

enum _Step { choosing, waiting, paid }

class _UpgradeScreenState extends State<UpgradeScreen>
    with WidgetsBindingObserver {
  PremiumOffer? _offer;
  String? _loadError;

  String _period = 'month';
  String? _tierId;

  _Step _step = _Step.choosing;
  bool _busy = false;

  /// The plan as it was when the user went to the website. A different
  /// plan afterwards means the payment went through.
  PremiumOffer? _before;
  Timer? _poll;

  /// How many more times to ask before giving the user the choice.
  int _pollsLeft = 0;
  bool _timedOut = false;
  bool _checking = false;

  /// The latest thing to tell the user, and whether it is bad news.
  String? _note;
  bool _noteIsError = false;

  /// The plan as the server said after the payment.
  PaymentStatus? _paid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Nobody is looking any more, so stop asking. The plan is checked
    // again whenever the app is opened.
    _poll?.cancel();
    Billing.watching = false;
    super.dispose();
  }

  /// Back in the app: most likely the user has just finished paying.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _step == _Step.waiting) _check();
  }

  Future<void> _load() async {
    // Plans are read for an account; a guest is shown "create one" instead.
    if (!Account.instance.isSignedIn) return;
    setState(() => _loadError = null);
    try {
      final offer = await Billing.plans();
      // What the server just said is the plan: the rest of the app
      // follows at once.
      unawaited(
        Entitlements.instance.apply(
          premium: offer.premium,
          tier: offer.tier,
          tierName: offer.tierName,
          expires: offer.expires,
        ),
      );
      if (!mounted) return;
      setState(() {
        _offer = offer;
        final ids = [for (final t in offer.tiers) t.id];
        if (!ids.contains(_tierId)) {
          // Start on the plan the user already has, else the first one.
          _tierId = ids.contains(offer.tier)
              ? offer.tier
              : ids.isEmpty
              ? null
              : ids.first;
        }
        // Monthly first, unless nothing is sold by the month.
        _period = offer.tiers.any((t) => t.option('month') != null)
            ? 'month'
            : 'year';
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = e.toString());
    }
  }

  void _say(String? text, {bool error = false}) {
    _note = text;
    _noteIsError = error;
  }

  void _setStep(_Step step) {
    _step = step;
    Billing.watching = step == _Step.waiting;
    if (step != _Step.waiting) {
      _poll?.cancel();
      _poll = null;
    }
  }

  // ---- What is chosen -------------------------------------------------

  PremiumTier get _tier => _offer!.tiers.firstWhere(
    (t) => t.id == _tierId,
    orElse: () => _offer!.tiers.first,
  );

  /// How [tier] is sold for the chosen period. A tier that is not sold
  /// that way shows the way it is sold.
  PlanOption _optionOf(PremiumTier tier) =>
      tier.option(_period) ?? tier.options.first;

  void _choose({String? tier, String? period}) {
    if (_busy) return;
    setState(() {
      _tierId = tier ?? _tierId;
      _period = period ?? _period;
      _say(null);
    });
  }

  // ---- Paying (on the website) ----------------------------------------

  /// Opens the website's pay page in the browser, then waits for the plan
  /// to change. With [again] the user is already waiting and only wants
  /// the page opened once more (its code works once and soon expires).
  Future<void> _openWebsite({bool again = false}) async {
    if (_busy) return;
    final offer = _offer!;
    final tier = _tier;
    setState(() {
      _busy = true;
      _say(null);
    });
    try {
      final url = await Billing.checkoutUrl(
        tier: tier.id,
        period: _optionOf(tier).period,
      );
      final opened = await (UpgradeScreen.openWebsite ?? SystemBridge.openUrl)(
        url,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (!opened) {
          _say(
            'Could not open the browser. Check that this phone has one, '
            'then try again.',
            error: true,
          );
        } else if (again) {
          _startPolling();
        } else {
          _before = Billing.last ?? offer;
          _say(null);
          _setStep(_Step.waiting);
          _startPolling();
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _say(e.toString(), error: true);
      });
    }
  }

  void _showPaid(PaymentStatus status) {
    _busy = false;
    _paid = status;
    _before = null;
    // Unlocks the paid features straight away, without a restart.
    unawaited(
      Entitlements.instance.apply(
        premium: status.premium,
        tier: status.tier,
        tierName: status.tierName,
        expires: status.expires,
      ),
    );
    // The plan line at the top follows the new plan.
    _offer = Billing.last ?? _offer;
    _say(null);
    _setStep(_Step.paid);
  }

  /// Asks the server every few seconds, for a good while: paying on the
  /// website takes longer than answering a prompt.
  void _startPolling() {
    _timedOut = false;
    _pollsLeft =
        UpgradeScreen.pollFor.inMilliseconds ~/
        UpgradeScreen.pollEvery.inMilliseconds;
    _poll?.cancel();
    _poll = Timer.periodic(UpgradeScreen.pollEvery, (_) {
      _pollsLeft--;
      _check();
    });
  }

  /// One question to the server: is the plan different from before?
  /// [asked] is true when the user tapped "Check again": only then is a
  /// problem reaching the server, or no change yet, worth showing.
  Future<void> _check({bool asked = false}) async {
    final before = _before;
    if (before == null || _checking || !mounted) return;
    _checking = true;
    if (asked) setState(() => _say(null));
    PaymentStatus? status;
    String? problem;
    try {
      status = await Billing.planChangedSince(before);
    } catch (e) {
      problem = e.toString();
    }
    _checking = false;
    // Cancelled, or the screen was left, while the server was answering.
    if (!mounted || !identical(_before, before)) return;
    setState(() {
      if (status != null) {
        _showPaid(status);
      } else if (asked) {
        if (problem != null) {
          _say(problem, error: true);
        } else {
          _say(
            'No payment has arrived yet. If you have just paid, give it a '
            'minute.',
          );
          // Keep watching for a while longer.
          _startPolling();
        }
      } else if (!_timedOut && _pollsLeft <= 0) {
        _timedOut = true;
        _poll?.cancel();
        _poll = null;
      }
    });
  }

  /// Stops waiting. If the user did pay, the plan changes the next time
  /// the app asks the server (whenever it is opened).
  void _cancel() => setState(() {
    _before = null;
    _setStep(_Step.choosing);
    _say(null);
  });

  // ---- What is shown --------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final offer = _offer;
    return Scaffold(
      appBar: AppBar(title: const Text('Plans')),
      body: AppBackground(
        child: SafeArea(
          child: !Account.instance.isSignedIn
              ? _AccountFirst(
                  onSignIn: () async {
                    await openSignIn(context);
                    if (mounted) _load();
                  },
                )
              : offer == null
              ? _loadError == null
                    ? const Center(child: CircularProgressIndicator())
                    : _LoadFailed(message: _loadError!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    _header(context, offer),
                    const SizedBox(height: 16),
                    ...switch (_step) {
                      _Step.choosing => _choosing(context, offer),
                      _Step.waiting => _waiting(context),
                      _Step.paid => _thanks(context),
                    },
                  ],
                ),
        ),
      ),
    );
  }

  /// The plan the user is on.
  Widget _header(BuildContext context, PremiumOffer offer) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return GlossCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Pill(
            offer.planLabel,
            icon: offer.premium
                ? Icons.workspace_premium_rounded
                : Icons.person_outline_rounded,
            color: offer.premium ? scheme.primary : null,
          ),
          const SizedBox(height: 12),
          Text(
            'Brain O\' Clock plans',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontFamily: AppTheme.display,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'You pay once. Nothing renews by itself.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurface.withValues(alpha: 0.62),
            ),
          ),
          // A paid plan the phone could not confirm for a while.
          if (Entitlements.instance.needsCheck) ...[
            const SizedBox(height: 8),
            Text(
              Entitlements.instance.unlockHint,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _choosing(BuildContext context, PremiumOffer offer) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurface.withValues(alpha: 0.62);
    final note = _note == null
        ? const <Widget>[]
        : [_Note(_note!, error: _noteIsError), const SizedBox(height: 14)];

    if (!offer.enabled || offer.tiers.isEmpty) {
      return [
        ...note,
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(
            offer.premium
                ? 'More time is not on sale right now.'
                : 'Plans are not on sale yet.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge?.copyWith(color: muted),
          ),
        ),
      ];
    }

    final tier = _tier;
    // The switch is only worth showing when it changes something.
    final bothWays = offer.tiers.any((t) => t.options.length > 1);

    return [
      if (bothWays) ...[
        _Segments(
          items: const [('month', 'Monthly', null), ('year', 'Yearly', null)],
          selected: _period,
          onChanged: _busy ? null : (period) => _choose(period: period),
        ),
        const SizedBox(height: 12),
      ],
      for (final t in offer.tiers)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _TierCard(
            tier: t,
            option: _optionOf(t),
            currency: offer.currency,
            // Buying the plan you are on adds its days on top.
            yours: offer.premium && offer.tier == t.id,
            selected: t.id == tier.id,
            onTap: _busy ? null : () => _choose(tier: t.id),
          ),
        ),
      const SizedBox(height: 8),
      ...note,
      PrimaryButton(
        onPressed: _busy ? null : _openWebsite,
        label: _busy ? 'One moment...' : 'Continue on the website',
      ),
      const SizedBox(height: 12),
      Text(
        'You pay on our website, with M-Pesa or a card, and a discount '
        'code goes in there too. Then come back to this app: your plan '
        'updates by itself.',
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(color: muted),
      ),
    ];
  }

  List<Widget> _waiting(BuildContext context) {
    final theme = Theme.of(context);
    return [
      GlossCard(
        child: Column(
          children: [
            if (_timedOut)
              Icon(
                Icons.hourglass_bottom_rounded,
                size: 36,
                color: theme.colorScheme.primary,
              )
            else
              const SizedBox(
                width: 36,
                height: 36,
                child: CircularProgressIndicator(strokeWidth: 3.5),
              ),
            const SizedBox(height: 16),
            Text(
              _timedOut
                  ? 'Still waiting for the payment. If you have paid, tap '
                        'Check again.'
                  : 'Finish paying on the website, then come back here.',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            if (!_timedOut) ...[
              const SizedBox(height: 8),
              Text(
                'This screen changes by itself when the payment arrives.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.62),
                ),
              ),
            ],
            if (_note != null) ...[
              const SizedBox(height: 14),
              _Note(_note!, error: _noteIsError),
            ],
            const SizedBox(height: 18),
            if (_timedOut)
              SizedBox(
                width: double.infinity,
                child: PrimaryButton(
                  onPressed: _checking ? null : () => _check(asked: true),
                  label: _checking ? 'Checking...' : 'Check again',
                ),
              )
            else
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: _busy ? null : () => _openWebsite(again: true),
                  child: Text(_busy ? 'One moment...' : 'Open the website again'),
                ),
              ),
            TextButton(onPressed: _cancel, child: const Text('Cancel')),
          ],
        ),
      ),
    ];
  }

  List<Widget> _thanks(BuildContext context) {
    final theme = Theme.of(context);
    final paid = _paid!;
    final name = paid.tierName.isEmpty ? 'Premium' : paid.tierName;
    return [
      GlossCard(
        child: Column(
          children: [
            const Icon(
              Icons.check_circle_rounded,
              size: 44,
              color: AppColors.success,
            ),
            const SizedBox(height: 12),
            Text(
              paid.expires == null
                  ? 'You are on $name.'
                  : 'You are on $name until ${Billing.day(paid.expires!)}.',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Thank you. Anything new in your plan is downloading now.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: PrimaryButton(
                onPressed: () => Navigator.pop(context),
                label: 'Done',
              ),
            ),
          ],
        ),
      ),
    ];
  }
}

/// A row of choices where one is on: "Monthly / Yearly", "M-Pesa / Card".
class _Segments extends StatelessWidget {
  final List<(String id, String label, IconData? icon)> items;
  final String selected;
  final ValueChanged<String>? onChanged;
  const _Segments({
    required this.items,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          for (final (id, label, icon) in items)
            Expanded(
              child: Semantics(
                button: true,
                selected: id == selected,
                child: Material(
                  color: id == selected
                      ? scheme.primary.withValues(alpha: 0.18)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: onChanged == null ? null : () => onChanged!(id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 11,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (icon != null) ...[
                            Icon(
                              icon,
                              size: 18,
                              color: id == selected
                                  ? scheme.primary
                                  : scheme.onSurface.withValues(alpha: 0.62),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: id == selected
                                    ? scheme.primary
                                    : scheme.onSurface.withValues(alpha: 0.62),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A tier the user can pick: its name, what it gives and its price.
class _TierCard extends StatelessWidget {
  final PremiumTier tier;
  final PlanOption option;
  final String currency;
  final bool yours;
  final bool selected;
  final VoidCallback? onTap;
  const _TierCard({
    required this.tier,
    required this.option,
    required this.currency,
    required this.yours,
    required this.selected,
    required this.onTap,
  });

  /// What the year saves against twelve separate months, as
  /// "Save KES 1,100". Null when it saves nothing or cannot be compared.
  String? get _saving {
    final month = tier.option('month');
    if (option.period != 'year' || month == null) return null;
    final saved = month.price * 12 - option.price;
    return saved > 0 ? 'Save ${Billing.money(saved, currency)}' : null;
  }

  /// The feature lines, with the daily AI allowance added when none of
  /// them already gives the number.
  List<String> get _lines {
    final limit = tier.aiDailyLimit;
    final said = RegExp('(^|[^0-9])$limit([^0-9]|\$)');
    return [
      ...tier.features,
      if (limit > 0 && !tier.features.any(said.hasMatch))
        '$limit AI requests a day',
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurface.withValues(alpha: 0.62);
    final saving = _saving;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: scheme.onSurface.withValues(alpha: selected ? 0.07 : 0.03),
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                width: 2,
                color: selected
                    ? scheme.primary
                    : scheme.onSurface.withValues(alpha: 0.10),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            tier.name,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontFamily: AppTheme.display,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (yours) Pill('Your plan', color: scheme.primary),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: selected
                          ? scheme.primary
                          : scheme.onSurface.withValues(alpha: 0.4),
                    ),
                  ],
                ),
                if (tier.description.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    tier.description,
                    style: TextStyle(color: muted, height: 1.35),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: Billing.money(option.price, currency),
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontFamily: AppTheme.display,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          TextSpan(
                            text: ' / ${option.period}',
                            style: TextStyle(color: muted),
                          ),
                        ],
                      ),
                    ),
                    if (saving != null) Pill(saving, color: AppColors.success),
                    if (yours && option.days > 0)
                      Pill('Adds ${plural(option.days, 'day')}'),
                  ],
                ),
                const SizedBox(height: 10),
                for (final line in _lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            Icons.check_rounded,
                            size: 17,
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            line,
                            style: const TextStyle(height: 1.35),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A message in a tinted box: red for a problem, plain otherwise.
class _Note extends StatelessWidget {
  final String text;
  final bool error;
  const _Note(this.text, {required this.error});

  @override
  Widget build(BuildContext context) {
    final color = error
        ? Theme.of(context).colorScheme.error
        : Theme.of(context).colorScheme.onSurface;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: error ? 0.12 : 0.07),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(text, style: TextStyle(color: color, height: 1.35)),
    );
  }
}

/// Shown to someone without an account: a plan needs one.
class _AccountFirst extends StatelessWidget {
  final VoidCallback onSignIn;
  const _AccountFirst({required this.onSignIn});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.person_add_alt_1_rounded,
              size: 36,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              'Create an account first',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              'A plan belongs to your account, so it follows you to a new '
              'phone. Creating one is free.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: 16),
            PrimaryButton(label: 'Create account', onPressed: onSignIn),
          ],
        ),
      ),
    );
  }
}

/// The plans could not be read: say why and offer another go.
class _LoadFailed extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _LoadFailed({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 36,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }
}
