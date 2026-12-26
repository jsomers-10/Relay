"""Build the bundled, offline IPTV-org index from channels, feeds and logos JSON."""
import collections, json, re, sys, unicodedata
from pathlib import Path

def records(name):
    return json.loads((Path(sys.argv[1]) / (name + '.json')).read_text())

def clean(value):
    return ''.join(c for c in unicodedata.normalize('NFKD', value.lower()) if c.isalnum() or c == '+')

def quality(value):
    return re.sub(r'(?i)(?:^|\s+)(?:UHD|FHD|HD|SD|4K|8K|1080[pi]|720p|2160p)$', '', value).strip()

logos = collections.defaultdict(list)
for logo in records('logos'):
    if logo['in_use'] and logo['url'].startswith('https://'):
        score = (logo['url'].startswith('https://upload.wikimedia.org/'), logo['width'] or 0)
        logos[logo['channel'], logo['feed']].append((score, logo['url']))

feeds = collections.defaultdict(list)
for feed in records('feeds'):
    feeds[feed['channel']].append(feed)

stations, ids = {}, {}
names = collections.defaultdict(set)
for c in records('channels'):
    if c['closed'] or c['replaced_by']:
        continue
    key, title, country = c['id'], c['name'], c['country']
    labels = [title] + c['alt_names']
    choices = list(logos[key, None])
    for f in feeds[key]:
        if not quality(f['name']) or f['is_main']:
            choices.extend(logos[key, f['id']])
    logo = max(choices, default=(0, ''))[1]
    stations[key] = [title, country, logo]
    ids[key.lower()] = key
    for label in labels:
        names[clean(label)].add(key)
    for f in feeds[key]:
        region = quality(f['name'])
        target = key
        if region:
            target = key + '@' + f['id']
            image = max(logos[key, f['id']], default=(0, logo))[1]
            stations[target] = [title + ' · ' + region, country, image]
            for label in labels:
                for suffix in [region] + f['alt_names']:
                    if quality(suffix):
                        names[clean(label + ' ' + quality(suffix))].add(target)
        ids[(key+'@'+f['id']).lower()] = target

# Quality variants of the same regional name share one automatic match.
for alias, keys in names.items():
    grouped = {}
    for key in sorted(keys, key=lambda x: (len(x), x)):
        grouped.setdefault((key.split('@')[0], stations[key][0]), key)
    names[alias] = list(grouped.values())
names.pop('', None)
print(len(stations), len(names), len(ids))
Path('Stations.json').write_text(json.dumps(dict(stations=stations, ids=ids, names=names),
                                           ensure_ascii=False, separators=(',', ':'))+'\n')
