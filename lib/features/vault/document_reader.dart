import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../experience.dart';

class DocumentReader extends StatefulWidget {
  final File file;
  final bool pdf;
  const DocumentReader(this.file, {super.key, required this.pdf});
  @override
  State<DocumentReader> createState() => _DocumentReaderState();
}
class _DocumentReaderState extends State<DocumentReader> {
  int page = 0;
  late Future<Object> content = _read();
  Future<Object> _read() async {
    if (widget.pdf) {
      return (await platform.invokeMapMethod<String, dynamic>('readPdfPage', {'path': widget.file.path, 'page': page}))!;
    }
    if (await widget.file.length() > 2 * 1024 * 1024) throw const FormatException();
    return widget.file.readAsString();
  }
  @override
  Widget build(BuildContext context) => FutureBuilder<Object>(future: content, builder: (context, snap) {
    if (snap.hasError) return const Center(child: Text('Cannot open this document. The reader supports UTF-8 up to 2 MB and PDFs must be unlocked.', style: TextStyle(color: Colors.white)));
    if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
    if (!widget.pdf) return SingleChildScrollView(padding: const EdgeInsets.all(16), child: SelectableText(snap.data as String, style: const TextStyle(color: Colors.white)));
    final data = snap.data as Map<String,dynamic>;
    final count = data['count'] as int;
    void move(int delta) => setState(() { page += delta; content = _read(); });
    return Column(children: [
      Expanded(child: InteractiveViewer(key: ValueKey(page), child: Center(child: Image.memory(data['bytes'] as Uint8List)))),
      Row(mainAxisAlignment: MainAxisAlignment.center,children: [
        IconButton(onPressed: page == 0 ? null : () => move(-1), icon: const Icon(Icons.chevron_left, color: Colors.white), tooltip: 'Previous'),
        Text('${page + 1} / $count',style: const TextStyle(color: Colors.white)),
        IconButton(onPressed: page + 1 >= count ? null : () => move(1), icon: const Icon(Icons.chevron_right, color: Colors.white), tooltip: 'Next'),
      ]),
    ]);
  });
}
