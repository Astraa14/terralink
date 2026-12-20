import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:terra_link/main.dart';
import 'package:terra_link/services/auth_service.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('App loads login screen safely without initialized Supabase', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const TerraLinkApp());
    await tester.pump();

    expect(find.byType(TerraLinkApp), findsOneWidget);
    expect(find.text('TerraLink'), findsWidgets);
    expect(find.text('Guest'), findsOneWidget);
  });

  test('AuthService handles uninitialized Supabase and guest sign-in', () async {
    final auth = AuthService(enableSupabase: false);
    addTearDown(auth.dispose);

    expect(auth.isAuthenticated, isFalse);

    final emailResult = await auth.signInWithEmail('test@example.com', 'secret123');
    expect(emailResult, isFalse);
    expect(auth.lastError, isNotNull);

    final guestResult = await auth.signInAsGuest();
    expect(guestResult, isTrue);
    expect(auth.isAuthenticated, isTrue);
    expect(auth.currentUser?.uid, startsWith('guest_'));

    await auth.signOut();
    expect(auth.isAuthenticated, isFalse);
  });
}
