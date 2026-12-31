"""Exercise the bundled page in offline Chromium and import its actual download."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import uuid

from playwright.sync_api import sync_playwright, expect

bundle, models = [Path(p).resolve() for p in sys.argv[1:]]
files = ['OLD/Documents/minibrowser_state.json', 'LAB/source.miniccbackup', 'ASTRA/source.miniccbackup']

with TemporaryDirectory() as tmp, sync_playwright() as playwright:
    root = Path(tmp)
    browser = playwright.chromium.launch(executable_path=shutil.which('chromium'))
    page = browser.new_page(offline=True)
    errors, requests = [], []
    page.on('pageerror', lambda error: errors.append(str(error)))
    page.on('request', lambda req: requests.append(req.url))
    # file navigation is restricted on the cloud runner. Fulfill just the
    # document from disk. No server and no internet connection are needed.
    address = 'http://localhost/clean'
    page.route(address, lambda route: route.fulfill(body=bundle.read_bytes(), content_type='text/html'))
    page.goto(address)
    page.set_default_timeout(5000)
    for i, name in enumerate(files):
        page.locator('#source'+str(i)).set_input_files(models/name)
    page.click('#run')
    expect(page.locator('#metrics strong')).to_have_text(['4', '3', '1', '4', '5'])
    expect(page.locator('#save')).to_be_disabled()
    page.fill('#search', 'Đang đọc')
    expect(page.locator('#total')).to_have_text('1 mục')
    page.check('#approve')
    for button, name in [('report', 'review.json'), ('save', 'download.miniccbackup')]:
        with page.expect_download() as download:
            page.click('#'+button)
        download.value.save_as(root/name)
    report = json.loads((root/'review.json').read_text())
    assert report['summary']['tabs'] == 4 and not report['unresolved']
    data = (root/'download.miniccbackup').read_bytes()
    size = int.from_bytes(data[-8:], 'big')
    snapshot = data[8:-40-size]
    assert [t['id'] for t in json.loads(snapshot)['tabs']] == [t['id'] for t in report['tabs']]
    (root/'expected.json').write_bytes(snapshot)
    subprocess.run([models/'TARGET/run', root/'download.miniccbackup', root/'expected.json'], check=True)

    # Replace a file after approval. A bad package must invalidate the old preview.
    page.locator('#source1').set_input_files({
        'name':'bad.miniccbackup', 'mimeType':'application/octet-stream', 'buffer':b'bad'})
    expect(page.locator('#final')).to_be_hidden()
    expect(page.locator('#run')).to_be_disabled()
    expect(page.locator('.status.error')).to_have_count(1)
    old = json.loads((models/files[0]).read_text())
    child = next(t for t in old['tabs'] if 'groupRootID' in t)
    child['title'] = '<img src="missing" onerror="alert(1)">'
    child['groupTag'] = 'Khác'
    parent = next(t for t in old['tabs'] if t['id']==child['groupRootID'])
    parent['urlString'] = 'https://test.example/new'
    parent['id'] = child['groupRootID'] = str(uuid.uuid4())
    page.locator('#source1').set_input_files({
        'name':'test.json','mimeType':'application/json','buffer':json.dumps(old).encode()})
    page.click('#run')
    expect(page.locator('#approve')).to_be_disabled()
    expect(page.locator('#list select')).to_have_count(2)
    page.locator('#list select').nth(0).select_option('1')
    expect(page.locator('#save')).to_be_disabled()
    page.locator('#list select').nth(1).select_option('0')
    expect(page.locator('#approve')).to_be_enabled()
    expect(page.locator('#save')).to_be_disabled()
    page.locator('#nav button').nth(1).click()
    expect(page.locator('#list')).to_contain_text('<img')
    expect(page.locator('img')).to_have_count(0)
    page.check('#approve')
    expect(page.locator('#save')).to_be_enabled()
    page.locator('summary').nth(1).click()
    page.check('#joinNames')
    expect(page.locator('#final')).to_be_hidden()
    page.click('#run')
    expect(page.locator('#approve')).to_be_disabled()
    assert not errors and requests == [address], (errors,requests)
    print('Offline UI, approval, decisions, invalidation, private inputs and download passed',browser.version)
    browser.close()
