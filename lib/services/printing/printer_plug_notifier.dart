// lib/services/printing/printer_plug_notifier.dart
//
// 🔌 إشعار «طابعة جديدة متصلة» في أي شاشة (p283): مراقبة خفيفة لقائمة طابعات النظام
// (كل 6 ثوانٍ)؛ عند ظهور طابعة جديدة يظهر شريط أسفل الشاشة بزرّي تعيين فوريين.
// لا يعيّن شيئاً من تلقاء نفسه خارج الإعدادات — القرار بضغطة من المستخدم.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:printing/printing.dart';

import '../../models/printer_device.dart';
import '../settings_manager.dart';
import 'printer_watch.dart';

class PrinterPlugNotifier {
  PrinterPlugNotifier._();

  static StreamSubscription<Printer>? _sub;

  static void install(GlobalKey<NavigatorState> nav) {
    if (!PrinterWatch.supported || _sub != null) return;
    PrinterWatch.start(every: const Duration(seconds: 6));
    _sub = PrinterWatch.added.listen((p) {
      final ctx = nav.currentContext;
      if (ctx == null || !ctx.mounted) return;
      final m = ScaffoldMessenger.maybeOf(ctx);
      if (m == null) return;
      final d = PrinterDevice(name: p.name, address: p.url, connectionType: PrinterConnectionType.system);
      Future<void> set(bool receipt) async {
        if (receipt) {
          await SettingsManager.savePosThermalPrinter(d);
        } else {
          await SettingsManager.saveInvoicePrinter(d);
        }
        m
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            content: Text('«${p.name}» صارت ${receipt ? 'طابعة الكاشير' : 'طابعة الفواتير'}'),
            behavior: SnackBarBehavior.floating,
          ));
      }

      m
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          duration: const Duration(seconds: 12),
          behavior: SnackBarBehavior.floating,
          content: Row(children: [
            const Icon(Icons.print_rounded, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(child: Text('طابعة جديدة متصلة: ${p.name}')),
            TextButton(onPressed: () => set(true), child: const Text('للكاشير')),
            TextButton(onPressed: () => set(false), child: const Text('للفواتير')),
          ]),
        ));
    });
  }
}
