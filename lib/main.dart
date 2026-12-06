import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shelf_snap/core/theme/app_colors.dart';
import 'package:shelf_snap/core/theme/app_theme.dart';
import 'package:shelf_snap/firebase_options.dart';
import 'package:shelf_snap/features/auth/screens/auth_gate.dart';

Future<void> main() async {
  // Flutter needs its internal "engine binding" set up before any platform-specific code (like Firebase, which talks to native Android/iOS code) can run.
  // Normally runApp() does this for you automatically, but since we're doing async work before runApp(), we have to call this manually first.
  WidgetsFlutterBinding.ensureInitialized();
  await dotenv.load();
  // Firebase.initializeApp() connects your app to your Firebase project (the one you created with flutterfire configure).
  // DefaultFirebaseOptions.currentPlatform automatically picks the right config — Android config when running on Android,
  // iOS config on iOS, etc. — from the generated firebase_options.dart
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  // Keeps the last data on the device, so screens open with it straight
  // away and update once the server answers. Must be set before the first
  // Firestore call.
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
  );
  runApp(ProviderScope(child: MyApp()));
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ShelfSnap',
      theme: AppTheme.light,
      home: const AuthGate(),
      debugShowCheckedModeBanner: false,
      // Android 15 draws apps behind the system's back/home/recents buttons.
      // Every page, sheet and the navbar sits above them instead, on a strip
      // in the app's background. The keyboard still slides over it, and
      // SafeAreas further down see no bottom inset, so nothing pads twice.
      builder: (context, child) => ColoredBox(
        color: AppColors.background,
        child: SafeArea(
          top: false,
          left: false,
          right: false,
          child: child!,
        ),
      ),
    );
  }
}
