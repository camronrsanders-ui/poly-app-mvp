import '../config/compliance_policy.dart';
import 'callable_http.dart';

class ComplianceService {

  Future<void> recordAdultPolicyAcceptance({
    required String ageAssuranceMethod,
    required String ageSignalStatus,
  }) async {
    if (!allowedAgeAssuranceMethods.contains(ageAssuranceMethod)) {
      throw ArgumentError.value(
        ageAssuranceMethod,
        'ageAssuranceMethod',
        'Unsupported age assurance method.',
      );
    }
    if (ageSignalStatus.isEmpty || ageSignalStatus.length > 80) {
      throw ArgumentError.value(
        ageSignalStatus,
        'ageSignalStatus',
        'Invalid age signal status.',
      );
    }

    // Account identity and policy versions are derived by the trusted backend.
    // The client sends only the bounded age-assurance method/status; exact date
    // of birth never leaves this device through this service.
    await callFunction('recordAdultPolicyAcceptance', {
      'ageAssuranceMethod': ageAssuranceMethod,
      'ageSignalStatus': ageSignalStatus,
    });
  }
}
