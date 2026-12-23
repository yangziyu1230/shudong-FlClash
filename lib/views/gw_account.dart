import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/gw_client.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class GwAccountView extends ConsumerStatefulWidget {
  const GwAccountView({super.key});

  @override
  ConsumerState<GwAccountView> createState() => _GwAccountViewState();
}

class _GwAccountViewState extends ConsumerState<GwAccountView> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  String? _email;
  int? _profileId;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final service = GwService.instance;
    final email = await service.savedEmail();
    final profileId = await service.profileId();
    if (!mounted) return;
    setState(() {
      _email = email;
      _profileId = profileId;
      if (email != null) {
        _emailController.text = email;
      }
    });
  }

  Future<void> _pullSubscription() async {
    final subscription = await GwService.instance.fetchSubscription();
    final saved = await ref
        .read(profilesActionProvider.notifier)
        .saveGwSubscription(subscription);
    if (mounted) {
      setState(() {
        _profileId = saved.id;
      });
    }
  }

  Future<void> _run(
    Future<void> Function() action, {
    String? successMessage,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (successMessage != null && mounted) {
        dialogs.showBanner(successMessage, level: BannerLevel.success);
      }
    } catch (error) {
      final message = userFacingErrorMessage(error, currentAppLocalizations);
      if (mounted) {
        setState(() {
          _error = message;
        });
        dialogs.showBanner(message, level: BannerLevel.error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _handleLogin() async {
    final l10n = currentAppLocalizations;
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty) {
      setState(() => _error = l10n.emptyTip(l10n.gwEmail));
      return;
    }
    if (password.isEmpty) {
      setState(() => _error = l10n.emptyTip(l10n.password));
      return;
    }
    await _run(() async {
      final result = await GwService.instance.login(email, password);
      if (!result.success) {
        throw MessageException(
          result.message.isEmpty ? l10n.gwLoginFailed : result.message,
        );
      }
      await GwService.instance.saveEmail(email);
      if (mounted) {
        setState(() {
          _email = email;
          _passwordController.clear();
        });
      }
      await _pullSubscription();
    }, successMessage: l10n.gwSubscriptionUpdated);
  }

  Future<void> _handleLogout() async {
    await _run(() async {
      await GwService.instance.logout();
      if (mounted) {
        setState(() {
          _email = null;
          _passwordController.clear();
        });
      }
    });
  }

  Future<void> _handleUpdate() async {
    await _run(
      _pullSubscription,
      successMessage: currentAppLocalizations.gwSubscriptionUpdated,
    );
  }

  Widget _buildActions(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: ElasticButton(
              child: FilledButton(
                onPressed: _busy ? null : _handleUpdate,
                child: Text(
                  _profileId == null
                      ? l10n.gwPullSubscription
                      : l10n.gwUpdateSubscription,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ElasticButton(
              child: OutlinedButton(
                onPressed: _busy ? null : _handleLogout,
                child: Text(l10n.signOut),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildLogin(AppLocalizations l10n) {
    return [
      generateSection(
        title: l10n.signIn,
        items: [
          FormRow(
            title: l10n.gwEmail,
            trailing: FormRowTextField(
              controller: _emailController,
              hintText: l10n.gwEmail,
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              autocorrect: false,
              enableIMEPersonalizedLearning: false,
            ),
          ),
          FormRow(
            title: l10n.password,
            trailing: FormRowSecretTextField(
              controller: _passwordController,
              hintText: l10n.password,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => unawaited(_handleLogin()),
            ),
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: ElasticButton(
          child: FilledButton(
            onPressed: _busy ? null : _handleLogin,
            child: Text(l10n.signIn),
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildAccount(AppLocalizations l10n, Profile? profile) {
    final subscriptionInfo = profile?.subscriptionInfo;
    return [
      generateSection(
        title: l10n.account,
        items: [
          FormRow(title: l10n.gwEmail, trailing: Text(_email ?? '')),
          if (profile == null)
            ListItem(title: Text(l10n.gwNoSubscription))
          else ...[
            ListItem(title: Text(profile.realLabel)),
            if (subscriptionInfo != null && subscriptionInfo.total > 0)
              ListItem(
                title: SubscriptionInfoView(subscriptionInfo: subscriptionInfo),
              ),
            if (profile.lastUpdateDate != null)
              FormRow(
                title: l10n.lastUpdated,
                trailing: LastUpdateTimeText(
                  lastUpdateDate: profile.lastUpdateDate,
                  compact: true,
                ),
              ),
          ],
        ],
      ),
      _buildActions(l10n),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final profile = _profileId == null
        ? null
        : ref.watch(profileProvider(_profileId));
    final children = _email == null
        ? _buildLogin(l10n)
        : _buildAccount(l10n, profile);
    return Scaffold(
      title: l10n.gwAccount,
      isLoading: _busy,
      body: ListView(
        padding: context.listInsets.page().copyWith(
          top: context.contentTopPadding,
          bottom: 32 + context.bottomInset,
        ),
        children: [
          ...children,
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                _error!,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }
}
