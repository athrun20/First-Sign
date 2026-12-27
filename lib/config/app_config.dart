/// Compile-time app configuration (dart-defines / dart-define-from-file).
///
/// **Quote email (Formspree)**
/// ```bash
/// # Copy the example, paste your form URL, then run:
/// copy formspree.env.example.json formspree.env.json
/// flutter run -d edge --dart-define-from-file=formspree.env.json
/// ```
/// Or pass flags:
/// ```bash
/// flutter run -d edge --dart-define=FORMSPREE_ENDPOINT=https://formspree.io/f/xxxx
/// ```
///
/// **Optional Cloud Vision** (same env file as Formspree)
/// ```bash
/// # formspree.env.json → "GOOGLE_VISION_API_KEY": "AIza..."
/// flutter run -d windows --dart-define-from-file=formspree.env.json
/// # or: --dart-define=GOOGLE_VISION_API_KEY=...
/// ```
/// See `docs/VISION_API_SETUP.md`.
abstract final class AppConfig {
  /// Team inbox used in Formspree form settings + payload metadata.
  static const quoteTeamEmail = String.fromEnvironment(
    'QUOTE_TEAM_EMAIL',
    defaultValue: 'sanchezj24@live.com',
  );

  /// Raw contractor Formspree value (full URL or form id).
  static const formspreeEndpointRaw = String.fromEnvironment(
    'FORMSPREE_ENDPOINT',
  );

  /// Optional second form for homeowner confirmation / autoresponse.
  static const formspreeConfirmEndpointRaw = String.fromEnvironment(
    'FORMSPREE_CONFIRM_ENDPOINT',
  );

  /// Optional form used to fan-out invitee (matched contractor) lead emails.
  ///
  /// When blank, invitee notifications reuse [formspreeEndpoint] (best-effort
  /// via `_cc` / `email` fields). A dedicated form keeps team submissions clean.
  static const formspreeContractorNotifyEndpointRaw = String.fromEnvironment(
    'FORMSPREE_CONTRACTOR_NOTIFY_ENDPOINT',
  );

  /// Optional First Sign lead server (server/lead-router-worker.js), for
  /// example `https://first-sign-leads.<you>.workers.dev`.
  ///
  /// When set, quote requests go to this server, which emails the best
  /// matching contractor from the shared list, the owner and the homeowner.
  /// The Formspree settings are then not used. See docs/LEAD_ROUTER_SETUP.md.
  static const leadRouterUrlRaw = String.fromEnvironment('LEAD_ROUTER_URL');

  /// The lead server's `/leads` address, or empty when not set.
  static String get leadRouterEndpoint =>
      normalizeLeadRouterEndpoint(leadRouterUrlRaw);

  /// Shows the contractor tools (leads on this device, PDF branding, a local
  /// contractor list). Off by default: they aren't connected to the lead
  /// server, and `scripts/build_web_release.ps1` never turns them on.
  static const contractorTools = bool.fromEnvironment('CONTRACTOR_TOOLS');

  /// True when quote requests go to the lead server.
  static bool get leadRouterConfigured => leadRouterEndpoint.isNotEmpty;

  /// Accepts the worker's base address or its `/leads` address and returns
  /// the `/leads` address. Placeholders and non-https addresses give empty,
  /// except http on this computer (`localhost`, `127.0.0.1`) for testing.
  static String normalizeLeadRouterEndpoint(String raw) {
    final t = raw.trim();
    if (t.isEmpty || t.contains('<') || t.toUpperCase().contains('YOUR')) {
      return '';
    }
    final uri = Uri.tryParse(t);
    if (uri == null || uri.host.isEmpty) return '';
    final local = uri.host == 'localhost' || uri.host == '127.0.0.1';
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && local)) return '';
    var path = uri.path.replaceAll(RegExp(r'/+$'), '');
    if (!path.endsWith('/leads')) path = '$path/leads';
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: path,
    ).toString();
  }

  /// Normalized contractor endpoint (empty when not set).
  static String get formspreeEndpoint =>
      normalizeFormspreeEndpoint(formspreeEndpointRaw);

  /// Normalized confirm endpoint; falls back to primary when blank.
  static String get formspreeConfirmEndpoint {
    final c = normalizeFormspreeEndpoint(formspreeConfirmEndpointRaw);
    if (c.isNotEmpty) return c;
    return formspreeEndpoint;
  }

  /// Normalized invitee-notify endpoint; falls back to primary when blank.
  static String get formspreeContractorNotifyEndpoint {
    final n = normalizeFormspreeEndpoint(formspreeContractorNotifyEndpointRaw);
    if (n.isNotEmpty) return n;
    return formspreeEndpoint;
  }

  static bool get quoteEmailConfigured =>
      isValidFormspreeEndpoint(formspreeEndpoint);

  static bool get hasDedicatedConfirmEndpoint {
    final c = normalizeFormspreeEndpoint(formspreeConfirmEndpointRaw);
    final p = formspreeEndpoint;
    return isValidFormspreeEndpoint(c) && c != p;
  }

  static bool get hasDedicatedContractorNotifyEndpoint {
    final n = normalizeFormspreeEndpoint(formspreeContractorNotifyEndpointRaw);
    final p = formspreeEndpoint;
    return isValidFormspreeEndpoint(n) && n != p;
  }

  /// Accepts full URL or bare form id (`xyzabcde` → `https://formspree.io/f/xyzabcde`).
  static String normalizeFormspreeEndpoint(String raw) {
    var t = raw.trim();
    if (t.isEmpty) return '';
    if (t.contains('YOUR_FORM_ID') || t.contains('xxxxxxxx')) return '';

    // Bare form hash / id
    if (!t.contains('://') && !t.contains('/')) {
      final id = t.replaceAll(RegExp('[^a-zA-Z0-9]'), '');
      if (id.length < 6) return '';
      t = 'https://formspree.io/f/$id';
    }

    // formspree.io/f/xxx without scheme
    if (t.startsWith('formspree.io/')) {
      t = 'https://$t';
    }

    final uri = Uri.tryParse(t);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '';
    if (uri.scheme != 'https' && uri.scheme != 'http') return '';
    return uri.toString();
  }

  static bool isValidFormspreeEndpoint(String endpoint) {
    final t = normalizeFormspreeEndpoint(endpoint);
    if (t.isEmpty) return false;
    final uri = Uri.tryParse(t);
    if (uri == null) return false;
    // Prefer Formspree hosts; still allow custom form backends on https.
    final host = uri.host.toLowerCase();
    if (host.contains('formspree.io') || host.contains('formspree.com')) {
      return uri.pathSegments.isNotEmpty;
    }
    return uri.scheme == 'https' && uri.path.isNotEmpty;
  }
}
