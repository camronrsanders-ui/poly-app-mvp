import 'package:cloud_functions/cloud_functions.dart';

import '../config/monetization_config.dart';
import '../models/subscription_entitlement.dart';
import 'callable_http.dart';

class EntitlementService {
  Future<SubscriptionEntitlement> loadCurrent() async {
    final debugTier = debugSubscriptionTierOverride;
    if (debugTier != null) {
      return SubscriptionEntitlement.debug(debugTier);
    }

    try {
      final data = await callFunction('getMyEntitlements');
      return SubscriptionEntitlement.fromCallableData(
        Map<Object?, Object?>.from(data),
      );
    } on FirebaseFunctionsException {
      // Entitlement lookup fails closed. A network/backend problem must never
      // turn into paid access. The UI may show a retry state later, but the safe
      // functional fallback is the free tier.
      return const SubscriptionEntitlement.free(
        status: SubscriptionAccessStatus.unavailable,
        source: 'backend_unavailable',
      );
    }
  }
}
