import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';

import 'data/app_database.dart';
import 'data/draft_store.dart';
import 'data/product_repository.dart';
import 'data/product_transfer_service.dart';
import 'data/receipt_repository.dart';
import 'data/sale_repository.dart';
import 'data/supabase_sync_service.dart';
import 'features/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final db = await AppDatabase.open();
  runApp(StokTakipApp(db: db));
}

class StokTakipApp extends StatelessWidget {
  const StokTakipApp({super.key, required this.db});
  final AppDatabase db;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<AppDatabase>.value(value: db),
        Provider(create: (_) => ProductRepository(db)),
        Provider(create: (_) => ReceiptRepository(db)),
        Provider(create: (_) => SaleRepository(db)),
        Provider(create: (_) => DraftStore(db)),
        Provider(create: (_) => ProductTransferService(db)),
        ChangeNotifierProvider(create: (_) => SupabaseSyncService(db)),
      ],
      child: MaterialApp(
        title: 'Stok Takip',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
        locale: const Locale('tr', 'TR'),
        supportedLocales: const [Locale('tr', 'TR')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const HomeScreen(),
      ),
    );
  }
}
