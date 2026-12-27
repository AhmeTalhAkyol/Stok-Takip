import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/role_controller.dart';
import '../core/trusted_clock.dart';
import '../core/update_checker.dart';
import '../data/app_database.dart';
import '../data/supabase_sync_service.dart';
import 'price_history/price_history_screen.dart';
import 'product_search/product_search_screen.dart';
import 'receipt/receipt_history_screen.dart';
import 'receipt/receipt_start_screen.dart';
import 'sales/sales_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;
  int _searchRefreshTick = 0;
  int _historyRefreshTick = 0;
  int _priceHistoryRefreshTick = 0;
  int _clockSyncTick = 0;
  Timer? _syncTimer;

  @override
  void initState() {
    super.initState();
    // Supabase yapılandırıldıysa açılışta ve 2 dakikada bir arka planda senkronize et.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runAutoSync();
      _checkAppUpdate();
    });
    _syncTimer = Timer.periodic(const Duration(minutes: 2), (_) => _runAutoSync());
  }

  Future<void> _checkAppUpdate() async {
    await UpdateChecker.cleanupDownloadedApks();
    if (!mounted) return;
    final appDb = context.read<AppDatabase>();
    final res = await UpdateChecker.checkForUpdate();
    if (!mounted || res.status != UpdateCheckStatus.available || res.update == null) {
      return;
    }
    final dismissed = await UpdateChecker.getDismissedTag(appDb);
    if (!mounted || dismissed == res.update!.tagName) return;
    await showUpdateDialog(
      context,
      info: res.update!,
      currentVersion: res.currentVersion,
      appDb: appDb,
    );
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    super.dispose();
  }

  Future<void> _runAutoSync() async {
    if (!mounted) return;
    final appDb = context.read<AppDatabase>();
    final sync = context.read<SupabaseSyncService>();
    final clockUpdated = await TrustedClock.syncFromNetwork(appDb: appDb);
    final res = await sync.tryAutoSync();
    if (mounted) {
      try {
        await context.read<RoleController>().reloadPinFromDb();
      } catch (_) {}
    }
    if (mounted && (clockUpdated || res != null)) {
      setState(() {
        if (clockUpdated) _clockSyncTick++;
        if (res != null) {
          _searchRefreshTick++;
          _historyRefreshTick++;
          _priceHistoryRefreshTick++;
        }
      });
    }
  }

  static const _destinations = [
    NavigationDestination(icon: Icon(Icons.search), label: 'Ürünler'),
    NavigationDestination(icon: Icon(Icons.point_of_sale), label: 'Satış'),
    NavigationDestination(icon: Icon(Icons.inventory_2_outlined), label: 'Mal Kabul'),
    NavigationDestination(icon: Icon(Icons.receipt_long), label: 'Fiş/Fatura'),
    NavigationDestination(icon: Icon(Icons.show_chart), label: 'Fiyatlar'),
  ];

  void _selectTab(int i) {
    setState(() {
      _index = i;
      if (i == 0) _searchRefreshTick++;
      if (i == 3) _historyRefreshTick++;
      if (i == 4) _priceHistoryRefreshTick++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = isAdminRole(context);
    final destinations = isAdmin ? _destinations : _destinations.sublist(0, 2);
    final activeIndex = _index >= destinations.length ? 0 : _index;
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              selectedIndex: activeIndex,
              onDestinationSelected: _selectTab,
              labelType: NavigationRailLabelType.all,
              destinations: [
                for (final d in destinations)
                  NavigationRailDestination(icon: d.icon, label: Text(d.label)),
              ],
            ),
          Expanded(
            child: IndexedStack(
              index: activeIndex,
              children: [
                ProductSearchScreen(refreshTick: _searchRefreshTick),
                SalesScreen(isActive: activeIndex == 1),
                if (isAdmin) ...[
                  ReceiptStartScreen(clockSyncTick: _clockSyncTick),
                  ReceiptHistoryScreen(refreshTick: _historyRefreshTick),
                  PriceHistoryScreen(refreshTick: _priceHistoryRefreshTick),
                ],
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: activeIndex,
              onDestinationSelected: _selectTab,
              destinations: destinations,
            ),
    );
  }
}
