"""Create tvOS catalog metadata for the layered play mark."""
from pathlib import Path
import json

def write(directory, **metadata):
    directory.mkdir(exist_ok=True, parents=True)
    metadata['info'] = dict(version=1, author='DouyinRemoteTV')
    (directory / 'Contents.json').write_text(json.dumps(metadata, indent=2) + '\n')

def image(directory, name):
    write(directory, images=[dict(idiom='tv', scale=f'{i}x',filename=f'{name}@{i}x.png') for i in (1,2)])

root = Path('TV/Assets.xcassets')
write(root)
brand = root / 'AppIcon.brandassets'
items = []
for label, size, role, name in [
        ('App Icon', '400x240', 'primary-app-icon', None),
        ('App Icon - App Store', '1280x768', 'primary-app-icon', None),
        ('Top Shelf Image', '1920x720', 'top-shelf-image', 'top'),
        ('Top Shelf Image Wide', '2320x720', 'top-shelf-image-wide', 'wide')]:
    path = brand / (label + ('.imageset' if name else '.imagestack'))
    items.append(dict(filename=path.name, size=size, role=role, idiom='tv'))
    if name:
        image(path, name)
    else:
        layers = []
        for key in ('Front','Middle','Back'):
            folder = path / (key + '.imagestacklayer')
            write(folder)
            image(folder / 'Content.imageset', key.lower())
            layers.append(dict(name=key, filename=folder.name))
        write(path, layers=layers)
write(brand, assets=items)
