import 'package:flutter/material.dart';

import 'product_search/product_search_screen.dart';
import 'receipt/receipt_history_screen.dart';
import 'receipt/receipt_start_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;
  int _searchRefreshTick = 0;
  int _historyRefreshTick = 0;

  static const _destinations = [
    NavigationDestination(icon: Icon(Icons.search), label: 'Ürün Arama'),
    NavigationDestination(icon: Icon(Icons.inventory_2_outlined), label: 'Mal Kabul'),
    NavigationDestination(icon: Icon(Icons.history), label: 'Fiş Geçmişi'),
  ];

  void _selectTab(int i) {
    setState(() {
      _index = i;
      if (i == 0) _searchRefreshTick++;
      if (i == 2) _historyRefreshTick++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      ProductSearchScreen(refreshTick: _searchRefreshTick),
      const ReceiptStartScreen(),
      ReceiptHistoryScreen(refreshTick: _historyRefreshTick),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 700;
    return Scaffold(
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              selectedIndex: _index,
              onDestinationSelected: _selectTab,
              labelType: NavigationRailLabelType.all,
              destinations: [
                for (final d in _destinations)
                  NavigationRailDestination(icon: d.icon, label: Text(d.label)),
              ],
            ),
          Expanded(child: IndexedStack(index: _index, children: pages)),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: _selectTab,
              destinations: _destinations,
            ),
    );
  }
}
