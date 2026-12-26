import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'android_timer.dart';

/// Adding Android's home screen widget from the app.
class HomeWidget {
  HomeWidget({
    Future<bool> Function()? canAdd,
    Future<void> Function()? add,
    @visibleForTesting bool? supported,
  })  : _canAdd = canAdd ?? canAddAndroidWidget,
        _add = add ?? addAndroidWidget,
        supported = supported ?? (!kIsWeb && Platform.isAndroid);

  final Future<bool> Function() _canAdd;
  final Future<void> Function() _add;

  /// Android only.
  final bool supported;

  /// Any failure is logged and counts as no.
  Future<bool> canAdd() async {
    if (!supported) return false;
    try {
      return await _canAdd();
    } catch (e) {
      _log('check whether a widget can be added', e);
      return false;
    }
  }

  /// The launcher then asks where to put it.
  Future<void> add() async {
    try {
      await _add();
    } catch (e) {
      _log('add the widget', e);
    }
  }

  void _log(String what, Object e) {
    // ignore: avoid_print
    print('[ERROR] Failed to $what: $e');
  }
}

/// Its section in Settings. Empty where the launcher can't add widgets for apps.
class HomeWidgetSection extends StatefulWidget {
  const HomeWidgetSection({super.key, required this.homeWidget});

  final HomeWidget homeWidget;

  @override
  State<HomeWidgetSection> createState() => _HomeWidgetSectionState();
}

class _HomeWidgetSectionState extends State<HomeWidgetSection> {
  bool _canAdd = false;

  @override
  void initState() {
    super.initState();
    widget.homeWidget.canAdd().then((canAdd) {
      if (mounted) setState(() => _canAdd = canAdd);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_canAdd) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        // Read out apart from the line below it, as the other headings are.
        Semantics(
          container: true,
          child: const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Widget',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
        ListTile(
          title: const Text('Home screen widget'),
          subtitle: const Text('Add your timer to the home screen'),
          onTap: widget.homeWidget.add,
        ),
      ],
    );
  }
}
