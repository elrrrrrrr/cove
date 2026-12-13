import unittest

from prepare_release import START, END, next_version, prepare


class DraftTests(unittest.TestCase):
    def setUp(self):
        self.releases = []
        self.tags = []
        self.writes = []

    def api(self, path, *, method='GET', pages=False, **payload):
        if path == 'commits/main':
            return {'sha': 'tested'}
        if path.startswith('releases?'):
            return self.releases
        if path.startswith('tags?'):
            return self.tags
        if path == 'releases/generate-notes':
            return {'body': 'Changes'}
        if method == 'GET':
            return self.releases[0]
        self.writes.append((method, path, payload))
        return {'html_url': 'draft'}

    def test_first_release_is_a_draft(self):
        prepare('tested', self.api)
        method, path, payload = self.writes[0]
        self.assertEqual((method, path), ('POST', 'releases'))
        self.assertTrue(payload['draft'])
        self.assertEqual(payload['tag_name'], 'v1.0.0')
        self.assertEqual(payload['target_commitish'], 'tested')

    def test_numeric_version_excludes_prereleases(self):
        self.assertEqual(next_version([
            dict(tag_name=name, draft=False, prerelease=pre)
            for name, pre in [('v1.0.9', False), ('v1.0.10', False), ('v2.0.0', True)]
        ]), 'v1.0.11')

    def test_refresh_preserves_title_and_manual_notes(self):
        self.releases = [dict(id=1, draft=True, tag_name='v1.0.0', updated_at='now',
                              author={'login': 'github-actions[bot]'}, body=f'前言{START}old{END}后记')]
        prepare('tested', self.api)
        method, path, payload = self.writes[0]
        self.assertEqual((method, path), ('PATCH', 'releases/1'))
        self.assertEqual(payload, dict(target_commitish='tested', body=f'前言{START}\nChanges\n{END}后记'))

    def test_protects_manual_draft_tags_and_stale_runs(self):
        prepare('old', self.api)
        self.tags = [dict(name='v1.0.0', commit={'sha': 'another'})]
        prepare('tested', self.api)
        self.tags = []
        self.releases = [dict(draft=True, author={'login': 'someone'})]
        prepare('tested', self.api)
        self.assertEqual(self.writes, [])


if __name__ == '__main__':
    unittest.main()
