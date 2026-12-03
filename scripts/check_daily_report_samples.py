"""Check extracted text for dropped content; PNGs remain the visual-review source."""
from pathlib import Path
root = Path('build/sample_reports')
long_text = (root / 'group_long.txt').read_text()
for key in ['workTasks', 'completedWork', 'workLocations', 'containerStatus', 'landfillStatus', 'problems', 'suggestions']:
    assert f'END_{key}_COMPLETE' in long_text, f'Lost final text in {key}'
assert '20261203-000001' in long_text, 'Official report number changed direction'
assert len(list((root / 'png').glob('group_long-*.png'))) > 1
for name in ['group_long','group_empty','group_draft','group_corrupt','municipality']:
    assert (root / f'{name}.pdf').is_file()
    assert (root / f'{name}.pdf').stat().st_size <= 10 * 1024 * 1024
    for page in (root / f'{name}.txt').read_text().split('\f'):
        if not page.strip():
            continue
        assert 'CleanOps' not in page
print('All sample reports preserve their final paragraphs and file-size limits.')
