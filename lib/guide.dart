import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'instance_lock.dart';

const String _guideSeenKey = 'guide_seen';

/// True until the guide has been seen, unless [usedBefore] or anything is
/// saved: then Uptime was used before the guide existed. Except on Android,
/// nothing is left of a stopped timer if no setting was ever changed, so those
/// people do get the guide. Any failure is logged and counts as no.
Future<bool> shouldShowGuide({required bool usedBefore}) async {
  if (!InstanceLock.isPrimary) return false;
  try {
    final prefs = await SharedPreferences.getInstance();
    final seen = prefs.getBool(_guideSeenKey);
    if (seen != null) return !seen;
    final show = !usedBefore && prefs.getKeys().isEmpty;
    // Saved either way: the next launch can't tell a new user any more.
    await prefs.setBool(_guideSeenKey, !show);
    return show;
  } catch (e) {
    _log('check whether the guide was seen', e);
    return false;
  }
}

Future<void> markGuideSeen() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_guideSeenKey, true);
  } catch (e) {
    _log('save that the guide was seen', e);
  }
}

void _log(String what, Object e) {
  // ignore: avoid_print
  print('[ERROR] Failed to $what: $e');
}

bool _isApple(TargetPlatform p) =>
    p == TargetPlatform.iOS || p == TargetPlatform.macOS;

typedef _GuidePage = ({IconData icon, String title, String text});

List<_GuidePage> _pages(TargetPlatform platform) => [
      (
        icon: Icons.airline_seat_recline_normal,
        title: 'Sit, stand, repeat',
        text: 'Choose how long to sit and stand, and press Start. You can '
            'add a walk every few cycles too.',
      ),
      (
        icon: Icons.notifications_active_outlined,
        title: 'Uptime tells you when to switch',
        text: _isApple(platform)
            ? 'You get a warning shortly before each switch. Need longer? '
                'Delay it by 5 or 10 minutes from the notification.'
            : "When it's time, choose Switch, Skip or Pause on the "
                "notification. The timer waits until you've switched, and "
                'reminds you until you answer.',
      ),
      switch (platform) {
        TargetPlatform.android => (
            icon: Icons.alarm,
            title: 'Two things to allow',
            text: 'Notifications, so Uptime can remind you. Alarms, so the '
                'reminders come on time. Uptime has no ads, no account and '
                'no tracking.',
          ),
        TargetPlatform.windows || TargetPlatform.linux => (
            icon: Icons.desktop_windows_outlined,
            title: 'Keep Uptime running',
            text: 'Reminders only come while Uptime is running. To close the '
                'window and keep them, turn on "Close to system tray" in '
                'Settings.',
          ),
        _ => (
            icon: Icons.notifications_outlined,
            title: 'Allow notifications',
            text: 'Uptime needs them to remind you. It has no ads, no account '
                'and no tracking.',
          ),
      },
    ];

/// Three short pages: on the first launch, and again from Settings.
class GuideScreen extends StatefulWidget {
  const GuideScreen({super.key, required this.onDone});

  /// Finished or skipped.
  final VoidCallback onDone;

  @override
  State<GuideScreen> createState() => _GuideScreenState();
}

class _GuideScreenState extends State<GuideScreen> {
  final PageController _controller = PageController();
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _goTo(int page) => _controller.animateToPage(page,
      duration: const Duration(milliseconds: 250), curve: Curves.easeInOut);

  @override
  Widget build(BuildContext context) {
    final pages = _pages(Theme.of(context).platform);
    final isLast = _page == pages.length - 1;
    // Back goes to the page before, and leaves from the first one.
    return PopScope(
      canPop: _page == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goTo(_page - 1);
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: PageView(
                  controller: _controller,
                  onPageChanged: (page) => setState(() => _page = page),
                  children: [for (final page in pages) _GuidePageView(page)],
                ),
              ),
              Text(
                '${_page + 1} of ${pages.length}',
                semanticsLabel: 'Page ${_page + 1} of ${pages.length}',
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: OverflowBar(
                  alignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Keeps its space, so the other button stays put.
                    Visibility(
                      visible: !isLast,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: TextButton(
                        onPressed: widget.onDone,
                        child: const Text('Skip'),
                      ),
                    ),
                    FilledButton(
                      onPressed:
                          isLast ? widget.onDone : () => _goTo(_page + 1),
                      child: Text(isLast ? 'Get started' : 'Next'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GuidePageView extends StatelessWidget {
  const _GuidePageView(this.page);

  final _GuidePage page;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // Scrolls when large text doesn't fit.
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            children: [
              Icon(page.icon,
                  size: 96, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 32),
              Semantics(
                header: true,
                child: Text(page.title,
                    style: text.headlineSmall, textAlign: TextAlign.center),
              ),
              const SizedBox(height: 16),
              Text(page.text,
                  style: text.bodyLarge, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}

List<({String question, String answer})> _answers(TargetPlatform platform) => [
      if (!_isApple(platform)) ...[
        (
          question: 'What does "Confirm each switch" do?',
          answer: 'When a phase ends, the timer waits and counts the time over '
              "until you say you've switched. Turn it off and the next phase "
              'starts by itself.',
        ),
        (
          question: 'What do Switch, Skip and Pause do?',
          answer: 'Switch starts the next phase. Skip passes over it. Pause '
              'stops the timer and its reminders until you resume.',
        ),
      ],
      switch (platform) {
        TargetPlatform.android => (
            question: 'Why are my reminders late?',
            answer: 'Android can hold reminders back to save battery. In '
                'Settings, check that "Alarms & reminders" is allowed. Some '
                'phones also have a battery setting that limits apps.',
          ),
        TargetPlatform.windows || TargetPlatform.linux => (
            question: "Why don't I get reminders?",
            answer: 'Uptime has to be running. Check too that notifications '
                'are on for it in your system settings.',
          ),
        _ => (
            question: "Why don't I get reminders?",
            answer: 'Check that notifications are allowed for Uptime in your '
                'system settings.',
          ),
      },
      switch (platform) {
        TargetPlatform.android => (
            question: 'Can I close the app?',
            answer: 'Yes. The timer and its reminders keep going, and you can '
                'answer from the notification or the home screen widget. Use '
                'Stop to end the timer.',
          ),
        TargetPlatform.windows || TargetPlatform.linux => (
            question: 'Can I close the window?',
            answer: 'Turn on "Close to system tray" in Settings first. '
                'Otherwise closing the window stops the reminders until you '
                'open Uptime again.',
          ),
        TargetPlatform.macOS => (
            question: 'Can I quit Uptime?',
            answer: 'Quitting ends the timer. Keep Uptime running to get '
                'reminders.',
          ),
        _ => (
            question: 'Can I close the app?',
            answer: 'Reminders are set for the next 16 phases. Open Uptime '
                'now and then to set more.',
          ),
      },
    ];

/// "How Uptime works" in Settings.
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('How Uptime works')),
      body: ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.replay),
            title: const Text('Show the guide again'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (context) =>
                    GuideScreen(onDone: () => Navigator.of(context).pop()),
              ),
            ),
          ),
          const Divider(),
          for (final a in _answers(Theme.of(context).platform))
            ListTile(
              title: Text(a.question),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(a.answer),
              ),
            ),
        ],
      ),
    );
  }
}
