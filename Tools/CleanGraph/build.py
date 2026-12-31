"""Bundle the two local scripts into one HTML file. No build dependencies."""
import sys
from pathlib import Path

root = Path(__file__).resolve().parent
html = (root/'index.html').read_text(encoding='utf8')
for name in ('core.js', 'ui.js'):
    script = (root/name).read_text(encoding='utf8')
    tag = f'<script src="{name}"></script>'
    assert html.count(tag) == 1 and '</script' not in script.lower()
    html = html.replace(tag, '<script>\n'+script+'</script>')
with Path(sys.argv[1]).open('x', encoding='utf8', newline='\n') as output:
    output.write(html)
