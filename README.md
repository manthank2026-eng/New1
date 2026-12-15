# Funding Rates (Delta Exchange vs Binance)

Updated Flutter project files with interval-normalized funding rate differences:
- **4h-to-4h Diff**: Normalizes both Delta Exchange and Binance funding rates to a 4-hour equivalent before taking the spread.
- **8h-to-8h Diff**: Normalizes both rates to an 8-hour equivalent before taking the spread.
- **24h Total Funding & 24h Diff**: Calculates each exchange's full 24-hour cumulative funding rate (`rate * (24 / intervalHours)`) and their 24-hour spread.

## How to Build
1. Extract this ZIP archive.
2. Run `flutter pub get` inside `funding_rates_project/`.
3. Build your APK with `flutter build apk --release` (or copy `lib/main.dart` into your existing project).
