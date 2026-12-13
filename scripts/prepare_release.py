"""Keep one unpublished release candidate for the latest tested main commit."""
import json
import os
import re
import subprocess

VERSION = re.compile(r'v([0-9]+)\.([0-9]+)\.([0-9]+)')
START = '<!-- cove:generated-notes -->'
END = '<!-- /cove:generated-notes -->'


def api(path, *, method='GET', pages=False, **payload):
    cmd = ['gh', 'api', '--method', method, f'repos/{os.environ["GITHUB_REPOSITORY"]}/{path}']
    if pages:
        cmd += ['--paginate', '--slurp']
    if payload:
        cmd += ['--input', '-']
    result = json.loads(subprocess.check_output(cmd, input=json.dumps(payload).encode() if payload else None))
    return [item for page in result for item in page] if pages else result


def next_version(releases):
    versions = [tuple(map(int, match.groups())) for release in releases
                if not release['draft'] and not release['prerelease']
                and (match := VERSION.fullmatch(release['tag_name']))]
    if not versions:
        return 'v1.0.0'
    major, minor, patch = max(versions)
    return f'v{major}.{minor}.{patch + 1}'


def prepare(sha, request=api):
    if request('commits/main')['sha'] != sha:
        return 'Superseded by a newer commit'
    releases = request('releases?per_page=100', pages=True)
    drafts = [r for r in releases if r['draft']]
    tag = next_version(releases)
    draft = None
    if drafts:
        if len(drafts) != 1:
            return 'Multiple drafts exist, leaving them untouched'
        draft = drafts[0]
        body = draft.get('body') or ''
        if (draft['author']['login'] != 'github-actions[bot]' or draft['tag_name'] != tag
                or body.count(START) != 1 or body.count(END) != 1 or body.index(START) > body.index(END)):
            return 'Manually managed draft, leaving it untouched'
    tags = request('tags?per_page=100', pages=True)
    if any(t['name'] == tag or t['commit']['sha'] == sha for t in tags):
        return 'Version or commit already tagged'
    target = dict(tag_name=tag, target_commitish=sha)
    notes = request('releases/generate-notes', method='POST', **target)['body']
    generated = f'{START}\n{notes.strip()}\n{END}'
    if draft:
        # PATCH never changes draft status or the release title.
        before, _, rest = body.partition(START)
        body = before + generated + rest.partition(END)[2]
        path = f'releases/{draft["id"]}'
        current = request(path)
        if not current['draft'] or current['updated_at'] != draft['updated_at']:
            return 'Draft changed during preparation'
        release = request(path, method='PATCH', body=body, target_commitish=sha)
    else:
        body = '适用于 iOS 26 及以上版本。下载未签名 IPA 后需自行签名安装。\n\n' + generated
        release = request('releases', method='POST', **target, name=f'Cove {tag}', draft=True, body=body)
    return release['html_url']


if __name__ == '__main__':
    print(prepare(os.environ['GITHUB_SHA']))
