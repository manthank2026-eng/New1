import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

void main() {
  runApp(const FundingRatesApp());
}

class FundingRatesApp extends StatelessWidget {
  const FundingRatesApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Funding Rates Arbitrage',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0E1117),
        cardColor: const Color(0xFF161B22),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF58A6FF),
          secondary: Color(0xFF3FB950),
        ),
      ),
      home: const FundingRatesScreen(),
    );
  }
}

class FundingComparison {
  final String symbol;
  final double deltaRate;
  final int deltaIntervalHours;
  final int? deltaNextFundingTime;
  final double binanceRate;
  final int binanceIntervalHours;
  final int? binanceNextFundingTime;

  FundingComparison({
    required this.symbol,
    required this.deltaRate,
    required this.deltaIntervalHours,
    this.deltaNextFundingTime,
    required this.binanceRate,
    required this.binanceIntervalHours,
    this.binanceNextFundingTime,
  });

  /// Hourly base rate for each exchange
  double get deltaHourlyRate =>
      deltaIntervalHours > 0 ? deltaRate / deltaIntervalHours : 0.0;
  double get binanceHourlyRate =>
      binanceIntervalHours > 0 ? binanceRate / binanceIntervalHours : 0.0;

  /// 4-Hour to 4-Hour normalized difference (Delta vs Binance)
  double get diff4Hour => (deltaHourlyRate * 4) - (binanceHourlyRate * 4);

  /// 8-Hour to 8-Hour normalized difference (Delta vs Binance)
  double get diff8Hour => (deltaHourlyRate * 8) - (binanceHourlyRate * 8);

  /// Matched interval (4h if either settles every 4h, otherwise 8h)
  int get matchedIntervalHours =>
      (deltaIntervalHours == 4 || binanceIntervalHours == 4) ? 4 : 8;

  double get intervalMatchedDiff =>
      (deltaHourlyRate - binanceHourlyRate) * matchedIntervalHours;

  /// 24-Hour Total Funding Rate for each exchange & Total 24h Difference
  double get delta24hTotal =>
      deltaIntervalHours > 0 ? deltaRate * (24 / deltaIntervalHours) : 0.0;
  double get binance24hTotal =>
      binanceIntervalHours > 0 ? binanceRate * (24 / binanceIntervalHours) : 0.0;
  double get diff24HourTotal => delta24hTotal - binance24hTotal;
}

enum SortMode {
  diff24hHighToLow,
  diff24hLowToHigh,
  diff4hHighToLow,
  diff8hHighToLow,
  symbolAsc,
}

class FundingRatesScreen extends StatefulWidget {
  const FundingRatesScreen({super.key});

  @override
  State<FundingRatesScreen> createState() => _FundingRatesScreenState();
}

class _FundingRatesScreenState extends State<FundingRatesScreen> {
  List<FundingComparison> _items = [];
  bool _loading = true;
  String? _error;
  String _searchQuery = '';
  SortMode _sortMode = SortMode.diff24hHighToLow;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _fetchFundingRates();
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _fetchFundingRates(silent: true),
    );
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  String _normalizeBaseSymbol(String rawSymbol) {
    var s = rawSymbol.toUpperCase().trim();
    if (s.endsWith('USDT')) s = s.substring(0, s.length - 4);
    if (s.endsWith('USD')) s = s.substring(0, s.length - 3);
    if (s.startsWith('1000')) s = s.substring(4);
    return s;
  }

  Future<void> _fetchFundingRates({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final responses = await Future.wait([
        http.get(Uri.parse('https://fapi.binance.com/fapi/v1/premiumIndex')),
        http.get(Uri.parse('https://fapi.binance.com/fapi/v1/fundingInfo')),
        http.get(Uri.parse('https://api.india.delta.exchange/v2/tickers')),
        http.get(Uri.parse('https://api.india.delta.exchange/v2/products')),
      ]);

      if (responses.any((r) => r.statusCode != 200)) {
        throw Exception('Failed to load exchange data');
      }

      final binancePremiumList = jsonDecode(responses[0].body) as List<dynamic>;
      final binanceInfoList = jsonDecode(responses[1].body) as List<dynamic>;
      final deltaTickersJson =
          jsonDecode(responses[2].body) as Map<String, dynamic>;
      final deltaProductsJson =
          jsonDecode(responses[3].body) as Map<String, dynamic>;

      // Map Binance funding intervals (defaults to 8h if not overridden in fundingInfo)
      final Map<String, int> binanceIntervals = {};
      for (final info in binanceInfoList) {
        final sym = info['symbol']?.toString() ?? '';
        final hours =
            int.tryParse(info['fundingIntervalHours']?.toString() ?? '8') ?? 8;
        binanceIntervals[sym] = hours;
      }

      // Map Binance perpetual rates
      final Map<String, Map<String, dynamic>> binanceMap = {};
      for (final item in binancePremiumList) {
        final sym = item['symbol']?.toString() ?? '';
        if (!sym.endsWith('USDT')) continue;
        final rate =
            double.tryParse(item['lastFundingRate']?.toString() ?? '');
        if (rate == null) continue;
        final base = _normalizeBaseSymbol(sym);
        binanceMap[base] = {
          'rate': rate,
          'interval': binanceIntervals[sym] ?? 8,
          'nextFundingTime':
              int.tryParse(item['nextFundingTime']?.toString() ?? ''),
        };
      }

      // Map Delta Exchange product funding intervals (in seconds -> hours)
      final Map<String, int> deltaIntervals = {};
      final deltaProducts =
          (deltaProductsJson['result'] as List<dynamic>?) ?? [];
      for (final prod in deltaProducts) {
        if (prod['contract_type'] == 'perpetual_futures') {
          final sym = prod['symbol']?.toString() ?? '';
          final seconds =
              int.tryParse(prod['funding_interval']?.toString() ?? '28800') ??
                  28800;
          deltaIntervals[sym] = (seconds ~/ 3600).clamp(1, 24);
        }
      }

      // Match Delta Exchange tickers with Binance
      final List<FundingComparison> combined = [];
      final deltaTickers =
          (deltaTickersJson['result'] as List<dynamic>?) ?? [];
      for (final ticker in deltaTickers) {
        if (ticker['contract_type'] != 'perpetual_futures') continue;
        final sym = ticker['symbol']?.toString() ?? '';
        final rawFunding = ticker['funding_rate']?.toString();
        if (rawFunding == null) continue;
        final deltaRate = (double.tryParse(rawFunding) ?? 0.0) / 100.0;
        final base = _normalizeBaseSymbol(sym);

        if (binanceMap.containsKey(base)) {
          final bData = binanceMap[base]!;
          combined.add(
            FundingComparison(
              symbol: base,
              deltaRate: deltaRate,
              deltaIntervalHours: deltaIntervals[sym] ?? 8,
              binanceRate: bData['rate'] as double,
              binanceIntervalHours: bData['interval'] as int,
              binanceNextFundingTime: bData['nextFundingTime'] as int?,
            ),
          );
        }
      }

      setState(() {
        _items = combined;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<FundingComparison> get _filteredAndSorted {
    final filtered = _items.where((item) {
      if (_searchQuery.isEmpty) return true;
      return item.symbol.toLowerCase().contains(_searchQuery.toLowerCase());
    }).toList();

    filtered.sort((a, b) {
      switch (_sortMode) {
        case SortMode.diff24hHighToLow:
          return b.diff24HourTotal.abs().compareTo(a.diff24HourTotal.abs());
        case SortMode.diff24hLowToHigh:
          return a.diff24HourTotal.abs().compareTo(b.diff24HourTotal.abs());
        case SortMode.diff4hHighToLow:
          return b.diff4Hour.abs().compareTo(a.diff4Hour.abs());
        case SortMode.diff8hHighToLow:
          return b.diff8Hour.abs().compareTo(a.diff8Hour.abs());
        case SortMode.symbolAsc:
          return a.symbol.compareTo(b.symbol);
      }
    });

    return filtered;
  }

  String _formatPct(double rate) {
    final pct = rate * 100;
    final sign = pct > 0 ? '+' : '';
    return '$sign${pct.toStringAsFixed(4)}%';
  }

  Color _rateColor(double rate) {
    if (rate > 0) return const Color(0xFF3FB950);
    if (rate < 0) return const Color(0xFFF85149);
    return Colors.grey;
  }

  @override
  Widget build(BuildContext context) {
    final list = _filteredAndSorted;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Delta vs Binance Funding'),
        actions: [
          PopupMenuButton<SortMode>(
            icon: const Icon(Icons.sort),
            initialValue: _sortMode,
            onSelected: (mode) => setState(() => _sortMode = mode),
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: SortMode.diff24hHighToLow,
                child: Text('24h Diff: High to Low'),
              ),
              PopupMenuItem(
                value: SortMode.diff24hLowToHigh,
                child: Text('24h Diff: Low to High'),
              ),
              PopupMenuItem(
                value: SortMode.diff4hHighToLow,
                child: Text('4h-to-4h Diff: High to Low'),
              ),
              PopupMenuItem(
                value: SortMode.diff8hHighToLow,
                child: Text('8h-to-8h Diff: High to Low'),
              ),
              PopupMenuItem(
                value: SortMode.symbolAsc,
                child: Text('Symbol: A to Z'),
              ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => _fetchFundingRates(),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              decoration: InputDecoration(
                hintText: 'Search coin (e.g. BTC, SAND, SAGA)...',
                prefixIcon: const Icon(Icons.search),
                filled: true,
                fillColor: const Color(0xFF161B22),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
              ),
              onChanged: (val) => setState(() => _searchQuery = val),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text('Error: $_error'))
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        itemCount: list.length,
                        itemBuilder: (context, index) {
                          final item = list[index];
                          return Card(
                            margin: const EdgeInsets.only(bottom: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        item.symbol,
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _rateColor(item.diff24HourTotal)
                                              .withOpacity(0.15),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          '24h Diff: ${_formatPct(item.diff24HourTotal)}',
                                          style: TextStyle(
                                            color:
                                                _rateColor(item.diff24HourTotal),
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      _ExchangeRateColumn(
                                        label:
                                            'Delta (${item.deltaIntervalHours}h)',
                                        rawRate: _formatPct(item.deltaRate),
                                        total24h:
                                            '24h: ${_formatPct(item.delta24hTotal)}',
                                        color: _rateColor(item.deltaRate),
                                      ),
                                      _ExchangeRateColumn(
                                        label:
                                            'Binance (${item.binanceIntervalHours}h)',
                                        rawRate: _formatPct(item.binanceRate),
                                        total24h:
                                            '24h: ${_formatPct(item.binance24hTotal)}',
                                        color: _rateColor(item.binanceRate),
                                      ),
                                    ],
                                  ),
                                  const Divider(height: 20),
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        '4h-to-4h Diff: ${_formatPct(item.diff4Hour)}',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: _rateColor(item.diff4Hour),
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        '8h-to-8h Diff: ${_formatPct(item.diff8Hour)}',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: _rateColor(item.diff8Hour),
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

class _ExchangeRateColumn extends StatelessWidget {
  final String label;
  final String rawRate;
  final String total24h;
  final Color color;

  const _ExchangeRateColumn({
    required this.label,
    required this.rawRate,
    required this.total24h,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: Colors.grey),
        ),
        const SizedBox(height: 2),
        Text(
          rawRate,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        Text(
          total24h,
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
      ],
    );
  }
}
