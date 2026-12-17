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

  Future<void> _discover(AppState state, ApiProviderConfig source) async {
    if (_busy || !_canApply(state, source)) return;
    setState(() => _busy = true);
    try {
      final count = await state.discoverProviderCapabilities(source);
      if (mounted && _canApply(state, source)) {
        showCladeToast(context, context.l10n.apiCapDiscovered(count));
      }
    } catch (_) {
      if (mounted) showCladeToast(context, context.l10n.apiCapDiscoveryError, isError: true);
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
            if (destination case final target?)
              _EndpointDetails(label: l.apiRouteDestination, provider: target),
            if (isFallback && destination != null)
              Material(
                type: MaterialType.transparency,
                child: CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.apiRouteApproveImages),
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

  Future<void> _override(AppState state, ApiProviderConfig source) async {
    final l = context.l10n;
    final updated = await showCladeModal<ProviderModelOverride>(
      context: context,
      title: l.apiCapManual,
      bodyBuilder: (_) => _CapabilityEditor(initial: state.providerCapability(source).override),
    );
    if (updated != null && _canApply(state, source)) {
      await _write(() => state.setProviderModelOverride(source, updated));
    }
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
    final route = state.providerRoute(source, kind);
    final destination = state.providers.where((p) => p.id == route?.destinationId).firstOrNull;
    final isFallback = kind == ProviderRouteKind.fallback;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(isFallback ? l.apiRouteFallback : l.apiRouteVision,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        if (destination == null) Text(l.apiRouteOff),
        if (destination != null)
          _EndpointDetails(label: l.apiRouteDestination, provider: destination),
        if (isFallback && route != null)
          Text(route.allowImages ? l.apiRouteImagesAllowed : l.apiRouteImagesNotAllowed),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton(
              onPressed: _busy || state.providers.length < 2 ? null : () => _configure(state, source, kind),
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
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final l = context.l10n;
    final source = _selected(state);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: CladeSetCard(
        padding: const EdgeInsets.all(14),
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.apiRoutesTitle, style: CladeFonts.serif(context, size: 19)),
              const SizedBox(height: 4),
              Text(l.apiRoutesIntro),
              if (source != null) ...[
                const SizedBox(height: 12),
                _ProviderPicker(
                  label: l.apiRouteSource,
                  providers: state.providers,
                  selected: source.id,
                  onChanged: _busy ? null : (id) => setState(() => _selectedId = id),
                ),
                const SizedBox(height: 10),
                _CapabilitiesBlock(value: state.providerCapability(source)),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: _busy ? null : () => _discover(state, source),
                      child: Text(l.apiCapDiscover),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _override(state, source),
                      child: Text(l.apiCapManual),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (state.providers.length < 2) Text(l.apiRouteAddProvider),
                _routeRow(state, source, ProviderRouteKind.fallback),
                const SizedBox(height: 8),
                _routeRow(state, source, ProviderRouteKind.vision),
              ],
            ],
          ),
          ValueListenableBuilder<ProviderUsageSummary>(
            valueListenable: state.providerUsageListenable,
            builder: (_, usage, _) => _UsageBlock(usage: usage),
          ),
          if (source != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _busy ? null : () => _editRates(state, source),
                child: Text(l.apiUsageRates),
              ),
            ),
        ],
      ),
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

  final String label;
  final String? hint;
  final List<ApiProviderConfig> providers;
  final String? selected;
  final ValueChanged<String?>? onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      DropdownButton<String>(
        isExpanded: true,
        value: selected,
        hint: hint == null ? null : Text(hint!),
        items: providers.map((p) => DropdownMenuItem(
          value: p.id,
          child: Text('${p.name} · ${p.normalizedModelId}', overflow: TextOverflow.ellipsis),
        )).toList(),
        onChanged: onChanged,
      ),
    ],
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
      Text('$label: ${provider.name} · ${provider.protocol.displayShortName} · ${provider.normalizedModelId}'),
      SelectableText(provider.normalizedBaseUrl),
    ],
  );
}

class _CapabilitiesBlock extends StatelessWidget {
  const _CapabilitiesBlock({required this.value});

  final ProviderCapabilityView value;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    String support(bool? flag) => switch (flag) {
      true => l.apiCapYes,
      false => l.apiCapNo,
      null => l.apiCapUnknown,
    };
    String source(ProviderCapabilityOrigin origin) => switch (origin) {
      ProviderCapabilityOrigin.metadata => l.apiCapMetadata,
      ProviderCapabilityOrigin.inferred => l.apiCapInferred,
      ProviderCapabilityOrigin.manual => l.apiCapManual,
      ProviderCapabilityOrigin.unknown => l.apiCapUnknown,
    };
    final window = value.contextTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.apiCapTitle, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text('${l.apiCapVision}: ${support(value.vision)} · ${source(value.visionSource)}'),
        Text('${l.apiCapReasoning}: ${support(value.reasoning)} · ${source(value.reasoningSource)}'),
        Text('${l.apiCapContext}: ${window == null ? l.apiCapUnknown : "$window Token"} · ${source(value.contextSource)}'),
      ],
    );
  }
}

class _CapabilityEditor extends StatefulWidget {
  const _CapabilityEditor({required this.initial});

  final ProviderModelOverride initial;

  @override
  State<_CapabilityEditor> createState() => _CapabilityEditorState();
}

class _CapabilityEditorState extends State<_CapabilityEditor> {
  final _form = GlobalKey<FormState>();
  late String _vision = _choice(widget.initial.vision);
  late String _reasoning = _choice(widget.initial.reasoning);
  late final TextEditingController _context = TextEditingController(
    text: widget.initial.contextTokens?.toString() ?? '',
  );

  String _choice(bool? value) => value == null ? 'auto' : value ? 'yes' : 'no';
  bool? _value(String choice) => choice == 'auto' ? null : choice == 'yes';

  @override
  void dispose() {
    _context.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    Widget field(String label, String value, ValueChanged<String> changed) =>
        DropdownButtonFormField<String>(
          decoration: InputDecoration(labelText: label),
          initialValue: value,
          isExpanded: true,
          items: [
            DropdownMenuItem(value: 'auto', child: Text(l.apiCapAuto)),
            DropdownMenuItem(value: 'yes', child: Text(l.apiCapYes)),
            DropdownMenuItem(value: 'no', child: Text(l.apiCapNo)),
          ],
          onChanged: (next) { if (next != null) changed(next); },
        );
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field(l.apiCapVision, _vision, (v) => _vision = v),
          const SizedBox(height: 10),
          field(l.apiCapReasoning, _reasoning, (v) => _reasoning = v),
          const SizedBox(height: 10),
          TextFormField(
            controller: _context,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: l.apiCapContext, helperText: l.apiCapContextHelp, helperMaxLines: 2),
            validator: (raw) {
              final text = (raw ?? '').trim();
              if (text.isEmpty) return null;
              final n = int.tryParse(text);
              return n == null || n < 1 || n > 2000000 ? l.apiCapContextInvalid : null;
            },
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () {
                if (_form.currentState!.validate()) {
                  Navigator.pop(context, ProviderModelOverride(
                    vision: _value(_vision), reasoning: _value(_reasoning),
                    contextTokens: int.tryParse(_context.text.trim()),
                  ));
                }
              },
              child: Text(l.save),
            ),
          ),
        ],
      ),
    );
  }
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
  const _UsageBlock({required this.usage});

  final ProviderUsageSummary usage;

  String _amount(double value) =>
      value > 0 && value < 0.000001 ? value.toStringAsPrecision(3) : value.toStringAsFixed(6);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.apiUsageTitle, style: CladeFonts.serif(context, size: 19)),
          const SizedBox(height: 5),
          Text(l.apiUsageAttempts(
            usage.modelAttempts, usage.successfulModelAttempts,
            usage.modelListAttempts, usage.connectionTestAttempts,
          )),
          Text(l.apiUsageReported(usage.reportedInputTokens, usage.reportedOutputTokens)),
          Text(l.apiUsageEstimated(usage.estimatedInputTokens, usage.estimatedOutputTokens)),
          if (usage.costs.isEmpty)
            Text(l.apiUsageNoCost)
          else ...[
            for (final cost in usage.costs)
              Text(l.apiUsageCost(cost.currency, _amount(cost.reported), _amount(cost.estimated))),
            Text(l.apiUsageCostNote),
          ],
        ],
      ),
    );
  }
}
