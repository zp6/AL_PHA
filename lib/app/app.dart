import 'package:feedback/feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:planyr/app/router.dart';
import 'package:planyr/app/theme.dart';
import 'package:planyr/features/auth/providers/auth_providers.dart';
import 'package:planyr/features/preferences/providers/preferences_providers.dart';
import 'package:planyr/features/sync/providers/sync_providers.dart';

class PlanyrApp extends ConsumerStatefulWidget {
  const PlanyrApp({super.key});

  @override
  ConsumerState<PlanyrApp> createState() => _PlanyrAppState();
}

class _PlanyrAppState extends ConsumerState<PlanyrApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (ref.read(authProvider).user == null) return;
    final sync = ref.read(syncProvider.notifier);
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        // Flush pending writes so quitting/backgrounding doesn't drop
        // the debounced changes.
        sync.flushPendingSync();
        break;
      case AppLifecycleState.resumed:
        // Pull any changes pushed from other devices while we were away.
        sync.syncNow();
        break;
      case AppLifecycleState.inactive:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(preferencesProvider);

    // BetterFeedback wraps the app so any screen can trigger the
    // screenshot + annotation overlay via BetterFeedback.of(context).
    // No overhead until invoked.
    //
    // Theme defaults to FeedbackThemeData.light() always — without
    // the explicit darkTheme + themeMode, the overlay rendered
    // black-on-dark text when the user's app was in dark mode and
    // the description sheet became unreadable.
    return BetterFeedback(
      theme: FeedbackThemeData.light(),
      darkTheme: FeedbackThemeData.dark(),
      themeMode: prefs.themeMode,
      child: MaterialApp.router(
        title: 'Planyr',
        debugShowCheckedModeBanner: false,
        theme: PlanyrTheme.light(fontFamily: prefs.fontFamily),
        darkTheme: PlanyrTheme.dark(fontFamily: prefs.fontFamily),
        themeMode: prefs.themeMode,
        routerConfig: router,
      ),
    );
  }
}
