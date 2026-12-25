/// The picture of the user's chat with only themselves: a note, not a face.
///
/// A `data:` url like a picture the user picked, so everything that already
/// draws or decodes those (share shortcuts, the share sheet, Sennit Web) shows
/// it. `WeftAvatar` knows this one and draws a note in the theme's colours
/// instead.
const String kNoteToSelfPicture =
    'data:image/png;base64,'
    'iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAMAAAD04JH5AAAAOVBMVEVbUMhsYMyEeNjY'
    '2PD///+ckNioqOTAwPCQhNi0tOTw5Pzw8Pzk5PBgYMx4bNjk5Px4eNjIxPBgVMzgp64i'
    'AAABCklEQVR42u2Z2w6CMBAFgXIRUKv+/8f6aiIJu5uzaMjMc5MZabEh2zQAAAAAAAAA'
    'AGCj7Zy0Un1Xejel0/mHPsQg+/19ENUzKNGAIjp/fZj2tzug2gMCCCDgM2Dcv4XGzIDJ'
    'sn5KDLhY1l8SA2bL+jnzDBhu2IHXkAACCEgNWMYNpvWwgOttc8X9sIDB+eVwvoDltncB'
    'Zx/CtWzB/wABBPxFwFo3eBwYUJ/fzK/fBoj84QCVPxog8wcDdP5YgNAfClD6IwFSfyBA'
    '6/cHiP3uALXfGyD3OwP0fl9Agt8VkOE3Dixqmt84sql5ftse1Dy/bWxXE/2mwWXN9DeG'
    '0e0j1w8AAAAAAAAAcGLe9QE8qTqhDbkAAAAASUVORK5CYII=';
