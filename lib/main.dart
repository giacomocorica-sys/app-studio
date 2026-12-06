import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'library_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const AppStudio());
}

class AppStudio extends StatelessWidget {
  const AppStudio({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF233D9C);
    return MaterialApp(
      title: 'App Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme:
            ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
      ),
      home: const LibraryScreen(),
    );
  }
}
