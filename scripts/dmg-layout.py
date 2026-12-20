"""Write Finder metadata on the mounted build volume without launching Finder."""
import sys
from pathlib import Path

from ds_store import DSStore
from mac_alias import Alias

root = Path(sys.argv[1]).resolve()
assert root.is_mount() and (root / 'ClashX.app').is_dir()
assert (root / 'Applications').is_symlink()
background = Alias.for_file(str(root / '.background.tiff'))
positions = {'ClashX.app': (139, 169), 'Applications': (421, 169)}
with DSStore.open(str(root / '.DS_Store'), 'w+') as store:
    store['.']['vSrn'] = ('long', 1)
    store['.']['icvl'] = ('type', b'icnv')
    store['.']['bwsp'] = {
        'WindowBounds': '{{220, 180}, {560, 326}}',
        'ShowSidebar': False, 'ContainerShowSidebar': False, 'ShowToolbar': False,
        'ShowStatusBar': False, 'ShowTabView': False, 'ShowPathbar': False,
        'PreviewPaneVisibility': False, 'SidebarWidth': 0,
    }
    store['.']['icvp'] = {
        'viewOptionsVersion': 1, 'arrangeBy': 'none', 'labelOnBottom': True,
        'iconSize': 104.0, 'textSize': 14.0, 'showIconPreview': True, 'showItemInfo': False,
        'gridOffsetX': 0.0, 'gridOffsetY': 0.0, 'gridSpacing': 100.0,
        'scrollPositionX': 0.0, 'scrollPositionY': 0.0,
        'backgroundType': 2, 'backgroundImageAlias': background.to_bytes(),
    }
    for name, point in positions.items():
        store[name]['Iloc'] = point
    # Keep metadata outside the installation area even with hidden files visible.
    for n, name in enumerate(('.fseventsd', '.background.tiff', '.DS_Store', '.Trashes', '.Spotlight-V100')):
        store[name]['Iloc'] = (800 + n * 150, 170)

with DSStore.open(str(root / '.DS_Store'), 'r') as store:
    assert store['.']['icvp']['backgroundImageAlias'] == background.to_bytes()
    for name, point in positions.items():
        assert store[name]['Iloc'] == point
