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

# Validate actual rendered content; never infer these properties from source strings.
def text_pages(name):
    def clean(page):
        return ''.join(c for c in unicodedata.normalize('NFKC',page)
                       if unicodedata.category(c) != 'Cf')
    return [clean(page) for page in (root/f'{name}.txt').read_text().split('\f') if page.strip()]
empty='\n'.join(text_pages('group_empty'))
assert 'الصور الميدانية' not in empty, 'Empty photo section must have no heading'
assert 'العوائق والمقترحات' not in empty, 'Empty narrative section heading'
assert empty.count('لا توجد صور موثقة') == 1
assert 'لم تُسجل' in empty or 'لم تسجل' in empty
for name in ['group_empty','group_draft']:
    for page in text_pages(name):
        assert 'مسودة' in page and 'غير معتمد' in page, 'Draft marker missing from page'
        assert 'مكان الختم' not in page, 'Draft must not offer an official stamp'
for name in ['group_long','group_corrupt','group_complete','municipality','group_long_caption']:
    pages=text_pages(name)
    stamp_pages=[p for p in pages if 'مكان الختم' in p]
    assert len(stamp_pages) == 1, f'Stamp/signatures must stay together in {name}'
    expected=['منسق البلدية','منسق مجلس الخدمات']
    if name != 'municipality': expected.append('مشرف المجموعة')
    for role in expected: assert role in stamp_pages[0], f'Signature separated from stamp: {role}'
    first=' '.join(pages[0].split())
    assert 'معتمد' in first
assert 'CAPTION_COMPLETE_END' in '\n'.join(text_pages('group_long_caption'))
print('Empty sections, status, draft markers, long captions and atomic signatures verified.')
