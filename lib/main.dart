import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'core/day_cutoff_store.dart';
import 'core/role_controller.dart';
import 'core/theme_controller.dart';
import 'core/trusted_clock.dart';
import 'data/app_database.dart';
import 'data/draft_store.dart';
import 'data/expense_repository.dart';
import 'data/product_repository.dart';
import 'data/product_transfer_service.dart';
import 'data/receipt_repository.dart';
import 'data/sale_repository.dart';
import 'data/supabase_auth_service.dart';
import 'data/supabase_sync_service.dart';
import 'features/auth/auth_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String? desktopDbPath;
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final supportDir = await getApplicationSupportDirectory();
    if (!await supportDir.exists()) {
      await supportDir.create(recursive: true);
    }
    desktopDbPath = p.join(supportDir.path, 'stok_takip.db');
  }
  final db = await AppDatabase.open(path: desktopDbPath);
  await TrustedClock.loadSavedOffset(db);
  final themeController = ThemeController(db);
  await themeController.load();
  final roleController = RoleController();
  final authService = SupabaseAuthService(db, roleController: roleController);
  await authService.load();
  runApp(StokTakipApp(
    db: db,
    themeController: themeController,
    roleController: roleController,
    authService: authService,
  ));
}

class StokTakipApp extends StatelessWidget {
  const StokTakipApp({
    super.key,
    required this.db,
    required this.themeController,
    required this.roleController,
    required this.authService,
  });

  final AppDatabase db;
  final ThemeController themeController;
  final RoleController roleController;
  final SupabaseAuthService authService;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AppDatabase>.value(value: db),
        ChangeNotifierProvider<ThemeController>.value(value: themeController),
        ChangeNotifierProvider<RoleController>.value(value: roleController),
        ChangeNotifierProvider<SupabaseAuthService>.value(value: authService),
        Provider(create: (_) => ProductRepository(db)),
        Provider(create: (_) => ReceiptRepository(db)),
        Provider(create: (_) => SaleRepository(db)),
        Provider(create: (_) => ExpenseRepository(db)),
        Provider(create: (_) => DayCutoffStore(db)),
        Provider(create: (_) => DraftStore(db)),
        Provider(create: (_) => ProductTransferService(db)),
        ChangeNotifierProvider(
          create: (_) => SupabaseSyncService(db, authService: authService),
        ),
      ],
      child: Builder(
        builder: (context) {
          final themeMode = context.watch<ThemeController>().mode;
          return MaterialApp(
            title: 'Stok Takip',
            debugShowCheckedModeBanner: false,
            themeMode: themeMode,
            theme: ThemeData(
              colorSchemeSeed: Colors.indigo,
              brightness: Brightness.light,
              useMaterial3: true,
            ),
            darkTheme: ThemeData(
              colorSchemeSeed: Colors.indigo,
              brightness: Brightness.dark,
              useMaterial3: true,
            ),
            locale: const Locale('tr', 'TR'),
            supportedLocales: const [Locale('tr', 'TR')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: const AuthGate(),
          );
        },
      ),
    );
  }
}
