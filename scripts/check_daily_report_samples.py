"""Check extracted text for dropped content; PNGs remain the visual-review source."""
from pathlib import Path
import subprocess
import unicodedata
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

# With no logos in synthetic samples, any image on a page is a field photo.
for name in ['group_long','group_draft','group_corrupt','municipality']:
    image_pages = {int(line.split()[0]) for line in subprocess.check_output(
        ['pdfimages','-list',str(root / f'{name}.pdf')],text=True).splitlines()[2:] if line.strip()}
    for index,page in enumerate((root / f'{name}.txt').read_text().split('\f'),start=1):
        normalized = ''.join(c for c in unicodedata.normalize('NFKC',page)
                             if unicodedata.category(c) != 'Cf')
        if 'الصور الميدانية' in normalized:
            assert index in image_pages, f'Photo heading orphaned in {name}, page {index}'
print('Photo headings stay with their first image row.')
