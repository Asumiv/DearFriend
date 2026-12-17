import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/api_provider.dart';
import '../models/api_request_usage.dart';
import '../models/provider_routing.dart';

/// Small device-only preferences and bounded aggregate counters. No prompt,
/// endpoint URL, API key, image, or error body is stored.
class ProviderPolicyStore {
  static const _policyKey = 'provider_routing_policy_v1';
  static const _usageKey = 'provider_routing_usage_v1';

  SharedPreferences? _prefs;
  Map<String, Object?> _policy = {};
  ProviderUsageSummary _usage = const ProviderUsageSummary();
  Future<void> _policyTail = Future.value();
  Future<void> _usageTail = Future.value();

  ProviderUsageSummary get usage => _usage;
  Future<void> get usageSettled => _usageTail;

  void restore(SharedPreferences prefs) {
    _prefs = prefs;
    _policy = _read(prefs, _policyKey);
    _usage = ProviderUsageSummary.fromJson(_read(prefs, _usageKey));
  }

  static Map<String, Object?> _read(SharedPreferences prefs, String key) {
    try {
      final raw = prefs.getString(key);
      if (raw == null || raw.length > 256 * 1024) return {};
      final parsed = jsonDecode(raw);
      return parsed is Map<String, dynamic> ? parsed : {};
    } catch (_) {
      return {};
    }
  }

  static String _routeKey(String sourceId, ProviderRouteKind kind) =>
      '$sourceId:${kind.name}';

  ApprovedProviderRoute? route(ApiProviderConfig source, ProviderRouteKind kind) {
    final record = ApprovedProviderRoute.fromJson(_row('routes', _routeKey(source.id, kind)));
    return record?.sourceFingerprint == providerRouteIdentity(source) ? record : null;
  }

  ProviderCapabilityView capability(ApiProviderConfig provider, ProviderCapabilityView hint) {
    final identity = providerRouteIdentity(provider);
    final cached = _row('discovered', identity);
    final detected = cached == null ? hint : ProviderCapabilityView.fromJson(cached);
    final override = ProviderModelOverride.fromJson(_row('overrides', identity));
    return ProviderCapabilityView(
      vision: override.vision ?? detected.vision,
      reasoning: override.reasoning ?? detected.reasoning,
      contextTokens: override.contextTokens ?? detected.contextTokens,
      visionSource: override.vision == null
          ? detected.visionSource : ProviderCapabilityOrigin.manual,
      reasoningSource: override.reasoning == null
          ? detected.reasoningSource : ProviderCapabilityOrigin.manual,
      contextSource: override.contextTokens == null
          ? detected.contextSource : ProviderCapabilityOrigin.manual,
      override: override,
    );
  }

  ProviderTokenPrice? price(String fingerprint) =>
      ProviderTokenPrice.fromJson(_row('prices', fingerprint));

  Future<void> saveRoute(String sourceId, ProviderRouteKind kind, ApprovedProviderRoute? route) =>
      _save('routes', _routeKey(sourceId, kind), route?.toJson());

  Future<void> saveDiscovered(String fingerprint, ProviderCapabilityView value) =>
      _save('discovered', fingerprint, value.toJson());

  Future<void> saveOverride(String fingerprint, ProviderModelOverride value) =>
      _save('overrides', fingerprint, value.isEmpty ? null : value.toJson());

  Future<void> savePrice(String fingerprint, ProviderTokenPrice? value) =>
      _save('prices', fingerprint, value?.toJson());

  Future<void> forgetRoutesFor(String providerId) => forgetRoutesForIds({providerId});

  Future<void> forgetRoutesForIds(Set<String> providerIds) {
    if (providerIds.isEmpty) return Future.value();
    final sourceKeys = {
      for (final id in providerIds)
        for (final kind in ProviderRouteKind.values) _routeKey(id, kind),
    };
    return _mutate((next) {
      final routes = _rows(next, 'routes');
      routes.removeWhere((key, json) => sourceKeys.contains(key) ||
          providerIds.contains(ApprovedProviderRoute.fromJson(json)?.destinationId));
      next['routes'] = routes;
    });
  }

  Object? _row(String group, String key) {
    final rows = _policy[group];
    return rows is Map ? rows[key] : null;
  }

  static Map<String, Object?> _rows(Map<String, Object?> policy, String group) {
    final value = policy[group];
    return value is Map<String, dynamic> ? Map.of(value) : {};
  }

  Future<void> _save(String group, String key, Object? value) => _mutate((next) {
    final rows = _rows(next, group)..remove(key);
    if (value != null) rows[key] = value;
    while (rows.length > 128) {
      rows.remove(rows.keys.first);
    }
    next[group] = rows;
  });

  Future<void> _mutate(void Function(Map<String, Object?>) mutate) {
    final operation = _policyTail.then((_) async {
      final prefs = _prefs;
      if (prefs == null) throw StateError('Local provider settings not initialized');
      final next = Map<String, Object?>.of(_policy);
      mutate(next);
      if (!await prefs.setString(_policyKey, jsonEncode(next))) {
        throw StateError('Could not save local provider settings');
      }
      _policy = next;
    });
    _policyTail = operation.catchError((Object _) {});
    return operation;
  }

  void record(ApiRequestUsage attempt) {
    final prefs = _prefs;
    if (prefs == null) return;
    final old = _usage;
    final list = attempt.kind == ApiRequestKind.modelList;
    final test = attempt.kind == ApiRequestKind.connectionTest;
    final isModel = !list && !test;
    // Connection checks also invoke a model and can consume tokens. Only
    // their attempt count is separate; keep their usage in honest totals.
    final input = !list ? attempt.inputTokens : null;
    final output = !list ? attempt.outputTokens : null;
    final estimatedInput = !list && input == null ? attempt.estimatedInputTokens : null;
    final estimatedOutput = !list && output == null ? attempt.estimatedOutputTokens : null;
    final costs = {for (final cost in old.costs) cost.currency: cost};
    final price = !list ? this.price(attempt.providerFingerprint) : null;
    final totalInput = input ?? estimatedInput;
    final totalOutput = output ?? estimatedOutput;
    final reported = input != null && output != null;
    if (price != null && totalInput != null && totalOutput != null &&
        (attempt.succeeded || reported) &&
        (costs.length < 32 || costs.containsKey(price.currency))) {
      final previous = costs[price.currency] ?? ProviderCostTotal(currency: price.currency);
      final cost = (totalInput * price.inputPerMillion + totalOutput * price.outputPerMillion) / 1000000;
      costs[price.currency] = ProviderCostTotal(
        currency: price.currency,
        reported: previous.reported + (reported ? cost : 0),
        estimated: previous.estimated + (reported ? 0 : cost),
      );
    }
    _usage = ProviderUsageSummary(
      modelAttempts: old.modelAttempts + (isModel ? 1 : 0),
      successfulModelAttempts: old.successfulModelAttempts + (isModel && attempt.succeeded ? 1 : 0),
      modelListAttempts: old.modelListAttempts + (list ? 1 : 0),
      connectionTestAttempts: old.connectionTestAttempts + (test ? 1 : 0),
      reportedInputTokens: old.reportedInputTokens + (input ?? 0),
      reportedOutputTokens: old.reportedOutputTokens + (output ?? 0),
      estimatedInputTokens: old.estimatedInputTokens + (estimatedInput ?? 0),
      estimatedOutputTokens: old.estimatedOutputTokens + (estimatedOutput ?? 0),
      costs: List.unmodifiable(costs.values),
    );
    final snapshot = jsonEncode(_usage.toJson());
    _usageTail = _usageTail.then((_) async {
      await prefs.setString(_usageKey, snapshot);
    }).catchError((Object _) {});
  }
}
