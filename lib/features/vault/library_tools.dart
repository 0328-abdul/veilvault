import 'package:flutter/material.dart';

import '../../experience.dart';
import '../../models/vault_file.dart';

Future<String?> editFileTags(BuildContext context, String current) {
  var input = current;
  return showDialog<String>(context: context, builder: (ctx) => AlertDialog(
    scrollable: true,
    title: const Text('File tags'),
    content: TextFormField(
      initialValue: current, maxLength: 240, autofocus: true,
      enableSuggestions: false, autocorrect: false,
      decoration: const InputDecoration(
        labelText: 'Comma-separated tags',
        helperText: 'Search by tag in this vault. Tags stay on this device.',
        helperMaxLines: 3,
      ),
      onChanged: (text) => input = text,
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
      FilledButton(onPressed: () {
        final tags = input.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toSet();
        Navigator.pop(ctx, tags.join(', '));
      }, child: const Text('Save')),
    ],
  ));
}

Future<VaultFile?> pickRecentFile(BuildContext context, List<VaultFile> files,
    VoidCallback clear) => showDialog<VaultFile>(context: context, builder: (ctx) => AlertDialog(
  title: const Text('Recently opened'),
  content: SizedBox(width: double.maxFinite,
    child: files.isEmpty ? const Text('No files opened since the last unlock.')
        : ListView.builder(shrinkWrap: true, itemCount: files.length, itemBuilder: (_, index) {
          final file = files[index];
          return ListTile(title: Text(file.originalName, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(storageSize(file.size)), onTap: () => Navigator.pop(ctx, file));
        })),
  actions: [
    if (files.isNotEmpty) TextButton(onPressed: () {
      clear();
      Navigator.pop(ctx);
    }, child: const Text('Clear history')),
    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
  ],
));

const folderLooks = [
  (Icons.folder, 'Default', Colors.amber),
  (Icons.photo_library, 'Photos', Colors.blue),
  (Icons.description, 'Documents', Colors.teal),
  (Icons.work, 'Work', Colors.indigo),
  (Icons.favorite, 'Personal', Colors.pink),
  (Icons.movie, 'Videos', Colors.deepPurple),
  (Icons.music_note, 'Music', Colors.orange),
];

Widget folderIcon(BuildContext context, int style, {double size = 42}) {
  final i = style >= 0 && style < folderLooks.length ? style : 0;
  final (icon, label, swatch) = folderLooks[i];
  final theme = Theme.of(context);
  return Icon(icon, size: size, semanticLabel: label, color: i == 0
      ? theme.colorScheme.primary
      : theme.brightness == Brightness.dark ? swatch.shade200 : swatch.shade800);
}

Future<int?> pickFolderStyle(BuildContext context) => showDialog<int>(context: context,
    builder: (ctx) => SimpleDialog(title: const Text('Folder appearance'), children: [
      for (var i = 0; i < folderLooks.length; i++)
        ListTile(leading: folderIcon(ctx, i, size: 28), title: Text(folderLooks[i].$2),
            onTap: () => Navigator.pop(ctx, i)),
    ]));
