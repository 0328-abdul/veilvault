import 'package:flutter/material.dart';

import '../../experience.dart';
import 'backup_controller.dart';

class RestoreSelection extends StatefulWidget {
  final BackupIndex index;
  final Set<String>? initial;
  const RestoreSelection(this.index, {super.key, this.initial});

  @override
  State<RestoreSelection> createState() => _RestoreSelectionState();
}

class _RestoreSelectionState extends State<RestoreSelection> {
  late final folders = {for (final folder in widget.index.folders) folder.id!: folder};
  final paths = <int, String>{};
  String path(int? id) {
    if (id == null) return 'Vault';
    return paths.putIfAbsent(id, () {
      final names = <String>[];
      final seen = <int>{};
      int? cursor = id;
      while (cursor != null && seen.add(cursor)) {
        final folder = folders[cursor];
        if (folder == null) break;
        names.add(folder.name);
        cursor = folder.parentId;
      }
      return names.reversed.join(' / ');
    });
  }

  late final selected = {
    for (final file in widget.index.files)
      if (widget.initial?.contains(file.encryptedFileName) ?? true) file.encryptedFileName,
  };
  late var visible = widget.index.files;
  void search(String value) {
    final query = value.trim().toLowerCase();
    setState(() => visible = query.isEmpty ? widget.index.files : widget.index.files.where((f) =>
        f.originalName.toLowerCase().contains(query) ||
        path(f.folderId).toLowerCase().contains(query)).toList());
  }

  @override
  Widget build(BuildContext context) {
    final all = visible.isNotEmpty && visible.every((f) => selected.contains(f.encryptedFileName));
    return Dialog.fullscreen(child: Scaffold(
      appBar: AppBar(title: const Text('Choose files'), leading: const CloseButton()),
      body: SafeArea(child: Column(children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(onChanged: search, autocorrect: false, enableSuggestions: false,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search files or folders'))),
        CheckboxListTile(value: all, title: Text('Select all shown (${visible.length})'),
          onChanged: visible.isEmpty ? null : (value) => setState(() {
            final names = visible.map((f) => f.encryptedFileName);
            if (value == true) { selected.addAll(names); } else { selected.removeAll(names); }
          })),
        Expanded(child: ListView.builder(itemCount: visible.length, itemBuilder: (context, i) {
          final file = visible[i];
          final name = file.encryptedFileName;
          return CheckboxListTile(value: selected.contains(name),
            title: Text(file.originalName), subtitle: Text('${path(file.folderId)} • ${storageSize(file.size)}'),
            onChanged: (checked) => setState(() {
              if (checked == true) { selected.add(name); } else { selected.remove(name); }
            }));
        })),
        Padding(padding: const EdgeInsets.all(12), child: Wrap(spacing: 12, children: [
          TextButton(onPressed: () => setState(selected.clear), child: const Text('Clear all')),
          FilledButton(onPressed: selected.isEmpty ? null : () => Navigator.pop(context, selected),
            child: Text('Review ${selected.length} of ${widget.index.files.length}')),
        ])),
      ])),
    ));
  }
}
