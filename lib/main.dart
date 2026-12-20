import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config/supabase_config.dart';
import 'screens/dashboard/dashboard_screen.dart';
import 'screens/terra_link_login_screen.dart';
import 'services/auth_service.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (SupabaseConfig.isConfigured) {
    await Supabase.initialize(
      url: SupabaseConfig.url,
      publishableKey: SupabaseConfig.publishableKey,
    );
  } else {
    debugPrint(
      'Supabase not configured — paste your URL and key in '
      'lib/config/supabase_config.dart',
    );
  }

  runApp(const TerraLinkApp());
}

class TerraLinkApp extends StatefulWidget {
  final AuthService? authService;

  const TerraLinkApp({super.key, this.authService});

  @override
  State<TerraLinkApp> createState() => _TerraLinkAppState();
}

class _TerraLinkAppState extends State<TerraLinkApp> {
  late final AuthService _authService;
  late final bool _ownsAuthService;

  @override
  void initState() {
    super.initState();
    _ownsAuthService = widget.authService == null;
    _authService = widget.authService ?? AuthService();
    _authService.addListener(_onAuthChanged);
  }

  void _onAuthChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _authService.removeListener(_onAuthChanged);
    if (_ownsAuthService) {
      _authService.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TerraLink',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      home: _authService.isAuthenticated
          ? DashboardScreen(authService: _authService)
          : TerraLinkLoginScreen(authService: _authService),
    );
  }
}
