part of 'handin_page.dart';

/// 交过以后：什么时候、交了哪些文件、邮件发给谁。
class _SentView extends ConsumerWidget {
  const _SentView({super.key, required this.handin, required this.fresh, required this.onAgain});

  final Handin handin;

  /// 刚刚发出去的。
  final bool fresh;
  final VoidCallback onAgain;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final record = handin.records.last;
    final now = ref.watch(assistantClockProvider)();

    Widget people(String label, List<MailPerson> all) => _Line(
          label: label,
          child: Text(all.map((p) => p.address).join('\n'), style: t.rowTitle.copyWith(height: 1.6)),
        );

    return RucPage(
      title: handin.title,
      large: false,
      padding: const EdgeInsets.only(bottom: Gap.xl),
      actions: [
        RucBarAction(
          icon: Icons.delete_outline_rounded,
          tooltip: l10n.handinDelete,
          onPressed: () => unawaited(_deleteHandin(context, ref.read(handinBookProvider.notifier), handin)),
        ),
      ],
      children: [
        const SizedBox(height: Gap.xl),
        Center(
          child: TweenAnimationBuilder(
            tween: Tween(begin: fresh ? 0.6 : 1.0, end: 1.0),
            duration: Motion.of(context, Motion.page),
            curve: Motion.enterCurve,
            builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
            child: Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(color: c.positive, shape: BoxShape.circle),
              child: Icon(Icons.check_rounded, size: 40, color: c.background),
            ),
          ),
        ),
        const SizedBox(height: Gap.l),
        Text(l10n.mailSent, style: t.pageTitle, textAlign: TextAlign.center),
        const SizedBox(height: Gap.xs),
        Text(
          l10n.agendaDayTime(formatDate(l10n, record.at, now: now), clockText(record.at)),
          style: t.label,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: Gap.s),
        if (record.files.isNotEmpty) ...[
          RucSectionLabel(text: l10n.handinFiles),
          HandinCard(
            padding: const EdgeInsets.symmetric(vertical: Gap.xs),
            child: Column(
              children: [for (final f in record.files) FileRow(name: f.name, meta: formatBytes(f.size))],
            ),
          ),
        ],
        RucSectionLabel(text: l10n.handinMail),
        HandinCard(
          child: Column(
            children: [
              people(l10n.mailTo, record.to),
              if (record.cc.isNotEmpty) people(l10n.mailCc, record.cc),
              _Line(label: l10n.mailSubject, last: true, child: Text(record.subject, style: t.rowTitle)),
            ],
          ),
        ),
        PluginSlot(point: homeworkDetail, data: HomeworkProps.handin(handin)),
        const SizedBox(height: Gap.m),
        HandinCard(
          padding: EdgeInsets.zero,
          child: InkWell(
            onTap: onAgain,
            child: SizedBox(
              height: 56,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                child: Row(
                  children: [
                    Expanded(child: Text(l10n.handinAgain, style: t.rowTitle)),
                    Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
