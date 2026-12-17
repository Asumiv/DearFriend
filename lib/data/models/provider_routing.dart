/// Device-only provider settings. These objects are never exported in a
/// provider backup, persona, history, or cloud-sync snapshot.
enum ProviderRouteKind { fallback, vision }
enum ProviderCapabilityOrigin { metadata, inferred, manual, unknown }

bool isProviderFingerprint(Object? value) =>
    value is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

class ApprovedProviderRoute {
  const ApprovedProviderRoute({
    required this.destinationId,
    required this.sourceFingerprint,
    required this.destinationFingerprint,
    required this.allowImages,
  });
  final String destinationId;
  final String sourceFingerprint;
  final String destinationFingerprint;
  final bool allowImages;

  Map<String, Object> toJson() => {
    'destinationId': destinationId, 'source': sourceFingerprint,
    'destination': destinationFingerprint, 'images': allowImages,
  };

  static ApprovedProviderRoute? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = value['destinationId'];
    final source = value['source'];
    final destination = value['destination'];
    if (id is! String || id.isEmpty || id.length > 256 ||
        !isProviderFingerprint(source) || !isProviderFingerprint(destination)) {
      return null;
    }
    return ApprovedProviderRoute(
      destinationId: id,
      sourceFingerprint: source as String,
      destinationFingerprint: destination as String,
      allowImages: value['images'] == true,
    );
  }
}

class ProviderModelOverride {
  const ProviderModelOverride({this.vision, this.reasoning, this.contextTokens});
  final bool? vision;
  final bool? reasoning;
  final int? contextTokens;

  bool get isEmpty => vision == null && reasoning == null && contextTokens == null;

  Map<String, Object> toJson() => {
    'vision': ?vision,
    'reasoning': ?reasoning,
    'context': ?contextTokens,
  };

  static ProviderModelOverride fromJson(Object? value) {
    if (value is! Map) return const ProviderModelOverride();
    final context = value['context'];
    return ProviderModelOverride(
      vision: value['vision'] is bool ? value['vision'] as bool : null,
      reasoning: value['reasoning'] is bool ? value['reasoning'] as bool : null,
      contextTokens: context is int && context >= 1 && context <= 2000000 ? context : null,
    );
  }
}

class ProviderCapabilityView {
  const ProviderCapabilityView({
    this.vision, this.reasoning, this.contextTokens,
    this.visionSource = ProviderCapabilityOrigin.unknown,
    this.reasoningSource = ProviderCapabilityOrigin.unknown,
    this.contextSource = ProviderCapabilityOrigin.unknown,
    this.override = const ProviderModelOverride(),
  });

  final bool? vision;
  final bool? reasoning;
  final int? contextTokens;
  final ProviderCapabilityOrigin visionSource;
  final ProviderCapabilityOrigin reasoningSource;
  final ProviderCapabilityOrigin contextSource;
  final ProviderModelOverride override;

  Map<String, Object> toJson() => {
    'vision': ?vision,
    'reasoning': ?reasoning,
    'context': ?contextTokens,
    'visionSource': visionSource.name,
    'reasoningSource': reasoningSource.name,
    'contextSource': contextSource.name,
  };

  static ProviderCapabilityView fromJson(Object? value) {
    if (value is! Map) return const ProviderCapabilityView();
    ProviderCapabilityOrigin origin(Object? name) =>
        ProviderCapabilityOrigin.values.firstWhere(
          (item) => item != ProviderCapabilityOrigin.manual && item.name == name,
          orElse: () => ProviderCapabilityOrigin.unknown,
        );
    final parsed = ProviderModelOverride.fromJson(value);
    return ProviderCapabilityView(
      vision: parsed.vision,
      reasoning: parsed.reasoning,
      contextTokens: parsed.contextTokens,
      visionSource: origin(value['visionSource']),
      reasoningSource: origin(value['reasoningSource']),
      contextSource: origin(value['contextSource']),
    );
  }
}

class ProviderTokenPrice {
  const ProviderTokenPrice({
    required this.currency, required this.inputPerMillion, required this.outputPerMillion,
  });

  final String currency;
  final double inputPerMillion;
  final double outputPerMillion;

  bool get isValid => RegExp(r'^[A-Z]{3}$').hasMatch(currency) &&
      _validRate(inputPerMillion) && _validRate(outputPerMillion);

  static bool _validRate(num n) => n.isFinite && n >= 0 && n <= 100000;

  Map<String, Object> toJson() => {'currency': currency, 'input': inputPerMillion, 'output': outputPerMillion};

  static ProviderTokenPrice? fromJson(Object? value) {
    if (value is! Map) return null;
    final currency = value['currency'];
    final input = value['input'];
    final output = value['output'];
    if (currency is! String || input is! num || output is! num) return null;
    final result = ProviderTokenPrice(
      currency: currency, inputPerMillion: input.toDouble(), outputPerMillion: output.toDouble(),
    );
    return result.isValid ? result : null;
  }
}

class ProviderCostTotal {
  const ProviderCostTotal({required this.currency, this.reported = 0, this.estimated = 0});
  final String currency;

  /// Calculated from provider-reported tokens, not a billing statement.
  final double reported;

  /// At least part of the token usage was locally approximated.
  final double estimated;
}

class ProviderUsageSummary {
  const ProviderUsageSummary({
    this.modelAttempts = 0, this.successfulModelAttempts = 0,
    this.modelListAttempts = 0, this.connectionTestAttempts = 0,
    this.reportedInputTokens = 0, this.reportedOutputTokens = 0,
    this.estimatedInputTokens = 0, this.estimatedOutputTokens = 0, this.costs = const [],
  });

  final int modelAttempts;
  final int successfulModelAttempts;
  final int modelListAttempts;
  final int connectionTestAttempts;
  final int reportedInputTokens;
  final int reportedOutputTokens;
  final int estimatedInputTokens;
  final int estimatedOutputTokens;
  final List<ProviderCostTotal> costs;

  Map<String, Object> toJson() => {
    'attempts': modelAttempts, 'successes': successfulModelAttempts,
    'lists': modelListAttempts, 'tests': connectionTestAttempts,
    'reportedIn': reportedInputTokens, 'reportedOut': reportedOutputTokens,
    'estimatedIn': estimatedInputTokens, 'estimatedOut': estimatedOutputTokens,
    'costs': {for (final cost in costs) cost.currency: [cost.reported, cost.estimated]},
  };

  static ProviderUsageSummary fromJson(Object? value) {
    if (value is! Map) return const ProviderUsageSummary();
    int counter(String key) {
      final count = value[key];
      return count is int && count >= 0 ? count : 0;
    }
    final rawCosts = value['costs'];
    final costs = <ProviderCostTotal>[];
    if (rawCosts is Map) {
      for (final row in rawCosts.entries.take(32)) {
        final currency = row.key;
        final pair = row.value;
        if (currency is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(currency) ||
            pair is! List || pair.length != 2 || pair[0] is! num || pair[1] is! num) {
          continue;
        }
        final reported = (pair[0] as num).toDouble();
        final estimated = (pair[1] as num).toDouble();
        if (reported.isFinite && reported >= 0 && estimated.isFinite && estimated >= 0) {
          costs.add(ProviderCostTotal(currency: currency, reported: reported, estimated: estimated));
        }
      }
    }
    return ProviderUsageSummary(
      modelAttempts: counter('attempts'), successfulModelAttempts: counter('successes'),
      modelListAttempts: counter('lists'), connectionTestAttempts: counter('tests'),
      reportedInputTokens: counter('reportedIn'), reportedOutputTokens: counter('reportedOut'),
      estimatedInputTokens: counter('estimatedIn'), estimatedOutputTokens: counter('estimatedOut'),
      costs: List.unmodifiable(costs),
    );
  }
}
