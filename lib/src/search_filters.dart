import 'package:material_ui/material_ui.dart';

import 'pixiv_source.dart';

class SearchFiltersDialog extends StatefulWidget {
  const SearchFiltersDialog({required this.filters, super.key});

  final PixivSearchFilters filters;

  @override
  State<SearchFiltersDialog> createState() => _SearchFiltersDialogState();
}

class _SearchFiltersDialogState extends State<SearchFiltersDialog> {
  final _today = DateUtils.dateOnly(DateTime.now());
  late var _type = widget.filters.type;
  late var _start = widget.filters.start;
  late var _end = widget.filters.end;
  late var _exactTag = widget.filters.exactTag;

  DateTime _daysAgo(int days) =>
      DateTime(_today.year, _today.month, _today.day - days);

  void _selectDates(DateTime? start, DateTime? end) {
    setState(() {
      _start = start;
      _end = end;
    });
  }

  Future<void> _customDates() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2007),
      lastDate: _today,
      initialDateRange: _start == null || _end == null
          ? null
          : DateTimeRange(start: _start!, end: _end!),
      helpText: '选择发布日期',
      cancelText: '取消',
      confirmText: '确定',
      saveText: '确定',
      fieldStartLabelText: '开始日期',
      fieldEndLabelText: '结束日期',
    );
    if (mounted && range != null) _selectDates(range.start, range.end);
  }

  String _formatDate(DateTime date) => date.toIso8601String().split('T').first;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('搜索筛选'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('作品类型', style: textTheme.titleSmall),
              const SizedBox(height: 8),
              SegmentedButton<PixivSearchType>(
                segments: [
                  for (final type in PixivSearchType.values)
                    ButtonSegment(value: type, label: Text(type.label)),
                ],
                selected: {_type},
                showSelectedIcon: false,
                onSelectionChanged: (selection) =>
                    setState(() => _type = selection.single),
              ),
              const SizedBox(height: 18),
              Text('发布时间', style: textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ChoiceChip(
                    label: const Text('不限'),
                    selected: _start == null,
                    onSelected: (_) => _selectDates(null, null),
                  ),
                  for (final days in [7, 30])
                    ChoiceChip(
                      label: Text('近 $days 天'),
                      selected: _start == _daysAgo(days - 1) && _end == _today,
                      onSelected: (_) =>
                          _selectDates(_daysAgo(days - 1), _today),
                    ),
                  OutlinedButton.icon(
                    onPressed: _customDates,
                    icon: const Icon(Icons.date_range_outlined),
                    label: const Text('自定义'),
                  ),
                ],
              ),
              if (_start != null && _end != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '${_formatDate(_start!)} 至 ${_formatDate(_end!)}',
                    style: textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('精确标签'),
                value: _exactTag,
                onChanged: (enabled) => setState(() => _exactTag = enabled),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(defaultPixivSearchFilters),
          child: const Text('恢复默认'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(
            context,
          ).pop((type: _type, start: _start, end: _end, exactTag: _exactTag)),
          child: const Text('应用筛选'),
        ),
      ],
    );
  }
}
