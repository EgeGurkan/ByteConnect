import 'package:flutter_hbb/mobile/widgets/session_files.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_test/flutter_test.dart';

JobProgress _job(int total, int done, JobState state) => JobProgress()
  ..totalSize = total
  ..finishedSize = done
  ..state = state;

void main() {
  test('a file gets a name that Windows takes', () {
    expect(safeFileName('IMG_2026.jpg'), 'IMG_2026.jpg');
    expect(safeFileName('Ekran 12:30?.png'), 'Ekran 12_30_.png');
    expect(safeFileName(r'..\..\Windows\evil.dll'), 'evil.dll');
    expect(safeFileName('../../etc/passwd'), 'passwd');
    expect(safeFileName('rapor. '), 'rapor');
    for (final none in ['', '..', '/', '. .']) {
      expect(safeFileName(none), 'dosya', reason: none);
    }
  });

  test('a question names the file and not the place of its copy', () {
    expect(shownPath('/storage/0/files/.outgoing/3/foto 1.jpg'), 'foto 1.jpg');
    expect(shownPath('/storage/0/files/foto 1.jpg'), '/storage/0/files/foto 1.jpg');
    expect(shownPath(r'C:\Users\a\x.txt'), r'C:\Users\a\x.txt');
  });

  test('the progress counts bytes, and an empty file counts too', () {
    const run = JobState.inProgress;
    expect(progressOf([_job(100, 50, run), _job(300, 0, run)]), (0.125, false));
    expect(progressOf([_job(100, 100, run)]).$2, false);
    expect(progressOf([_job(100, 0, JobState.done), _job(0, 0, JobState.error)]),
        (1.0, true));
    // A file that grew while it was read never shows more than all of it.
    expect(progressOf([_job(10, 99, run)]).$1, 1.0);
  });
}
