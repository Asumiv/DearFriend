import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/app_l10n.dart';
import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/models/api_provider.dart';
import '../../data/models/provider_routing.dart';
import 'clade_ui.dart';

/// Device-only API controls. A destination choice is not a transfer approval.
class ProviderRoutingSection extends StatefulWidget {
  const ProviderRoutingSection({super.key});

  @override
  State<ProviderRoutingSection> createState() => _ProviderRoutingSectionState();
}

class _ProviderRoutingSectionState extends State<ProviderRoutingSection> {
  String? _selectedId;
  bool _busy = false;

  ApiProviderConfig? _selected(AppState state) =>
      state.providers.where((p) => p.id == _selectedId).firstOrNull ??
      state.providers.where((p) => p.id == state.defaultProviderId).firstOrNull ??
      state.providers.firstOrNull;

  bool _isCurrent(AppState state, ApiProviderConfig config) {
    if (!mounted || !identical(context.read<AppState>(), state)) return false;
    return state.providers.any((p) =>
        p.id == config.id &&
        p.protocol == config.protocol &&
        p.normalizedBaseUrl == config.normalizedBaseUrl &&
        p.normalizedModelId == config.normalizedModelId &&
        p.apiKey == config.apiKey);
  }

  bool _canApply(AppState state, ApiProviderConfig source, [ApiProviderConfig? destination]) {
    if (!mounted) return false;
    if (_selected(state)?.id == source.id &&
        _isCurrent(state, source) &&
        (destination == null || _isCurrent(state, destination))) {
      return true;
    }
    showCladeToast(context, context.l10n.apiRouteChanged, isError: true);
    return false;
  }

  Future<void> _write(Future<void> Function() op) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await op();
      if (mounted) showCladeToast(context, context.l10n.apiRouteSaved);
    } catch (_) {
      if (mounted) showCladeToast(context, context.l10n.apiRouteSaveError, isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _configure(
    AppState state,
    ApiProviderConfig source,
    ProviderRouteKind kind,
  ) async {
    final destinations = state.providers.where((p) => p.id != source.id).toList();
    if (destinations.isEmpty || _busy || !_canApply(state, source)) return;
    final l = context.l10n;
    var destination = destinations.where(
      (p) => p.id == state.providerRoute(source, kind)?.destinationId,
    ).firstOrNull;
    var allowImages = false;
    final isFallback = kind == ProviderRouteKind.fallback;
    final confirmed = await showCladeModal<bool>(
      context: context,
      title: isFallback ? l.apiRouteFallback : l.apiRouteVision,
      bodyBuilder: (_) => StatefulBuilder(builder: (ctx, setModal) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(isFallback ? l.apiRouteFallbackWarning : l.apiRouteVisionWarning),
            const SizedBox(height: 14),
            _EndpointDetails(label: l.apiRouteSource, provider: source),
            const SizedBox(height: 14),
            _ProviderPicker(
              label: l.apiRouteDestination,
              hint: l.apiRouteChooseDestination,
              providers: destinations,
              selected: destination?.id,
              onChanged: (id) => setModal(() {
                destination = destinations.where((p) => p.id == id).firstOrNull;
                allowImages = false;
              }),
            ),
            if (destination case final target?) ...[
              const SizedBox(height: 8),
              _EndpointDetails(label: l.apiRouteDestination, provider: target),
            ],
            if (isFallback && destination != null)
              Material(
                color: ctx.warm.surfaceSoft,
                borderRadius: BorderRadius.circular(CladeRadius.tile),
                child: CheckboxListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  title: Text(l.apiRouteApproveImages,
                    style: TextStyle(color: ctx.warm.body, fontSize: 13, height: 1.45)),
                  value: allowImages,
                  onChanged: (value) => setModal(() => allowImages = value == true),
                ),
              ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l.cancel)),
                FilledButton(
                  onPressed: destination == null ? null : () => Navigator.pop(ctx, true),
                  child: Text(l.apiRouteConfirm),
                ),
              ],
            ),
          ],
        );
      }),
    );
    final target = destination;
    if (confirmed != true || target == null || !_canApply(state, source, target)) return;
    await _write(() => state.setProviderRoute(
      source, target, kind: kind, allowImages: isFallback && allowImages,
    ));
  }

  Future<void> _editRates(AppState state, ApiProviderConfig source) async {
    final l = context.l10n;
    final initial = state.providerTokenPrice(source);
    final result = await showCladeModal<({ProviderTokenPrice? rate})>(
      context: context,
      title: l.apiUsageRates,
      bodyBuilder: (_) => _PriceEditor(initial: initial),
    );
    if (result != null && _canApply(state, source)) {
      await _write(() => state.setProviderTokenPrice(source, result.rate));
    }
  }

  Widget _routeRow(
    AppState state,
    ApiProviderConfig source,
    ProviderRouteKind kind,
  ) {
    final l = context.l10n;
    final warm = context.warm;
    final route = state.providerRoute(source, kind);
    final destination = state.providers.where((p) => p.id == route?.destinationId).firstOrNull;
    final isFallback = kind == ProviderRouteKind.fallback;
    final title = isFallback ? l.apiRouteFallback : l.apiRouteVision;
    final extra = isFallback && route != null
        ? (route.allowImages ? l.apiRouteImagesAllowed : l.apiRouteImagesNotAllowed)
        : destination != null && state.providerCapability(destination).vision == false
            ? l.apiRouteVisionUnavailable : null;

    return LayoutBuilder(builder: (context, constraints) {
      final actions = Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          CladePillBadge(
            label: route == null ? l.apiRouteOff : l.apiRouteApproved,
            teal: route != null,
          ),
          OutlinedButton(
            onPressed: _busy || state.providers.length < 2
                ? null : () => _configure(state, source, kind),
            child: Text(l.apiRouteConfigure),
          ),
          if (route != null)
            TextButton(
              onPressed: _busy ? null : () {
                if (_canApply(state, source)) {
                  _write(() => state.clearProviderRoute(source.id, kind));
                }
              },
              child: Text(l.apiRouteRevoke),
            ),
        ],
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CladeSetRow(
            leading: Icon(
              isFallback ? Icons.alt_route_rounded : Icons.image_outlined,
              color: warm.primary, size: 19,
            ),
            title: title,
            subtitle: destination == null ? null :
                '${destination.name} · ${destination.protocol.displayShortName} · ${destination.normalizedModelId}',
            trailing: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.49),
              child: actions,
            ),
          ),
          if (destination != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    destination.normalizedBaseUrl,
                    style: CladeFonts.mono(context, size: 11.5, color: warm.muted),
                  ),
                  if (extra != null) ...[
                    const SizedBox(height: 4),
                    Text(extra, style: TextStyle(color: warm.muted, fontSize: 12.5)),
                  ],
                ],
              ),
            ),
        ],
      );
    });
  }

  Widget _sourcePicker(AppState state, ApiProviderConfig source) {
    final l = context.l10n;
    return LayoutBuilder(
      key: const ValueKey('provider-model-panel'),
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 520;
        final picker = _ProviderPicker(
          label: compact ? l.apiRouteSource : null,
          providers: state.providers,
          selected: source.id,
          onChanged: _busy ? null : (id) => setState(() => _selectedId = id),
        );
        if (compact) {
          return Padding(padding: const EdgeInsets.all(16), child: picker);
        }
        return CladeSetRow(
          leading: Icon(Icons.key_outlined, color: context.warm.primary, size: 19),
          title: l.apiRouteSource,
          trailing: SizedBox(
            width: constraints.maxWidth * 0.54,
            child: Semantics(label: l.apiRouteSource, child: picker),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final l = context.l10n;
    final source = _selected(state);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (source != null) ...[
          CladeSetCard(
            key: const ValueKey('provider-routes-panel'),
            children: [
              _sourcePicker(state, source),
              _routeRow(state, source, ProviderRouteKind.fallback),
              _routeRow(state, source, ProviderRouteKind.vision),
              if (state.providers.length < 2)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
                  child: Text(l.apiRouteAddProvider, style: TextStyle(
                    color: context.warm.muted, fontSize: 12.5,
                  )),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        ValueListenableBuilder<ProviderUsageSummary>(
          valueListenable: state.providerUsageListenable,
          builder: (_, usage, _) => _UsageBlock(
            usage: usage,
            showRates: source != null,
            onEditRates: source == null || _busy ? null : () => _editRates(state, source),
          ),
        ),
      ],
    );
  }
}

class _ProviderPicker extends StatelessWidget {
  const _ProviderPicker({
    required this.label,
    required this.providers,
    this.hint,
    this.selected,
    this.onChanged,
  });

  final String? label;
  final List<ApiProviderConfig> providers;
  final String? hint;
  final String? selected;
  final ValueChanged<String?>? onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<String>(
    key: ValueKey(selected),
    initialValue: selected,
    isExpanded: true,
    hint: hint == null ? null : Text(hint!, overflow: TextOverflow.ellipsis),
    decoration: InputDecoration(
      labelText: label,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    ),
    items: providers.map((p) => DropdownMenuItem(
      value: p.id,
      child: Text('${p.name} · ${p.normalizedModelId}', overflow: TextOverflow.ellipsis),
    )).toList(),
    onChanged: onChanged,
  );
}

class _EndpointDetails extends StatelessWidget {
  const _EndpointDetails({required this.label, required this.provider});

  final String label;
  final ApiProviderConfig provider;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('$label · ${provider.name} · ${provider.protocol.displayShortName} · ${provider.normalizedModelId}',
        style: TextStyle(color: context.warm.ink, fontWeight: FontWeight.w500, fontSize: 13)),
      const SizedBox(height: 4),
      SelectableText(provider.normalizedBaseUrl,
        style: CladeFonts.mono(context, size: 12, color: context.warm.body)),
    ],
  );
}

class _PriceEditor extends StatefulWidget {
  const _PriceEditor({this.initial});

  final ProviderTokenPrice? initial;

  @override
  State<_PriceEditor> createState() => _PriceEditorState();
}

class _PriceEditorState extends State<_PriceEditor> {
  final _form = GlobalKey<FormState>();
  late final _currency = TextEditingController(text: widget.initial?.currency ?? '');
  late final _input = TextEditingController(text: widget.initial?.inputPerMillion.toString() ?? '');
  late final _output = TextEditingController(text: widget.initial?.outputPerMillion.toString() ?? '');

  double? _rate(String? raw) => double.tryParse((raw ?? '').trim());

  @override
  void dispose() {
    _currency.dispose();
    _input.dispose();
    _output.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    Widget rateField(String label, TextEditingController controller) => TextFormField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label),
      validator: (raw) {
        final amount = _rate(raw);
        return amount == null || !amount.isFinite || amount < 0 || amount > 100000 ? l.apiUsageRateInvalid : null;
      },
    );
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _currency,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(labelText: l.apiUsageCurrency),
            validator: (raw) => RegExp(r'^[a-zA-Z]{3}$').hasMatch((raw ?? '').trim())
                ? null : l.apiUsageCurrencyInvalid,
          ),
          const SizedBox(height: 10),
          rateField(l.apiUsageInputRate, _input),
          const SizedBox(height: 10),
          rateField(l.apiUsageOutputRate, _output),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              if (widget.initial != null)
                TextButton(
                  onPressed: () => Navigator.pop<({ProviderTokenPrice? rate})>(context, (rate: null)),
                  child: Text(l.apiUsageClearRates),
                ),
              FilledButton(
                onPressed: () {
                  if (!_form.currentState!.validate()) return;
                  final price = ProviderTokenPrice(
                    currency: _currency.text.trim().toUpperCase(),
                    inputPerMillion: _rate(_input.text)!,
                    outputPerMillion: _rate(_output.text)!,
                  );
                  Navigator.pop<({ProviderTokenPrice? rate})>(context, (rate: price));
                },
                child: Text(l.save),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UsageBlock extends StatelessWidget {
  const _UsageBlock({
    required this.usage, required this.showRates, this.onEditRates,
  });

  final ProviderUsageSummary usage;
  final bool showRates;
  final VoidCallback? onEditRates;

  String _amount(double value) =>
      value > 0 && value < 0.000001 ? value.toStringAsPrecision(3) : value.toStringAsFixed(6);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final warm = context.warm;
    return CladeSetCard(
      key: const ValueKey('provider-usage-panel'),
      children: [
        LayoutBuilder(builder: (context, constraints) => CladeSetRow(
          leading: Icon(Icons.bar_chart_outlined, size: 19, color: warm.primary),
          title: l.apiUsageTitle,
          subtitle: l.apiUsageAttempts(
            usage.modelAttempts, usage.successfulModelAttempts,
            usage.modelListAttempts, usage.connectionTestAttempts,
          ),
          trailing: showRates ? ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.42),
            child: OutlinedButton(
              onPressed: onEditRates,
              child: Text(l.apiUsageRates, textAlign: TextAlign.center),
            ),
          ) : null,
        )),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: LayoutBuilder(builder: (context, constraints) {
            final a = _UsageTile(
              title: l.apiUsageReportedLabel, input: usage.reportedInputTokens,
              output: usage.reportedOutputTokens,
            );
            final b = _UsageTile(
              title: l.apiUsageEstimatedLabel, input: usage.estimatedInputTokens,
              output: usage.estimatedOutputTokens,
            );
            return constraints.maxWidth >= 420
                ? Row(children: [Expanded(child: a), const SizedBox(width: 8), Expanded(child: b)])
                : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    a, const SizedBox(height: 8), b,
                  ]);
          }),
        ),
        if (usage.costs.isEmpty)
          CladeSetRow(
            leading: Icon(Icons.receipt_long_outlined, size: 19, color: warm.primary),
            title: l.apiUsageCostTitle,
            subtitle: l.apiUsageNoCost,
          )
        else ...[
          for (final cost in usage.costs)
            CladeSetRow(
              leading: Icon(Icons.receipt_long_outlined, size: 19, color: warm.primary),
              title: '${l.apiUsageCostTitle} · ${cost.currency}',
              subtitle: l.apiUsageCost(_amount(cost.reported), _amount(cost.estimated)),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
            child: Text(l.apiUsageCostNote, style: TextStyle(color: warm.muted, fontSize: 12)),
          ),
        ],
      ],
    );
  }
}

class _UsageTile extends StatelessWidget {
  const _UsageTile({required this.title, required this.input, required this.output});

  final String title;
  final int input;
  final int output;

  @override
  Widget build(BuildContext context) {
    final warm = context.warm;
    final l = context.l10n;
    final number = NumberFormat.decimalPattern(l.language.locale.toLanguageTag());
    Widget counter(int count, String label) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(number.format(count), style: CladeFonts.mono(context, size: 15, color: warm.ink)),
        Text(label, style: TextStyle(fontSize: 11.5, color: warm.muted)),
      ],
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: warm.surfaceSoft,
        borderRadius: BorderRadius.circular(CladeRadius.control),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(color: warm.muted, fontSize: 12, fontWeight: FontWeight.w500)),
            const SizedBox(height: 6),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: counter(input, l.apiUsageInputAmount)),
              const SizedBox(width: 8),
              Expanded(child: counter(output, l.apiUsageOutputAmount)),
            ]),
          ],
        ),
      ),
    );
  }
}
