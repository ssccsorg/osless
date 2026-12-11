import { createRoot } from 'react-dom/client';
// The pictures this deployment draws. Importing a package is what installs it.
// A board of records reads the shell and the graph; the map and the footage are not drawn here.
import '@ssccsorg/skene-view-shell';
import '@ssccsorg/skene-view-graph';
import { Frame, offTheShelf } from '@ssccsorg/skene-frame';
// The record's own detail, installed before the frame draws a member.
import './panels';
import { brand } from './brand';
import './styles.css';

const root = document.getElementById('root');
if (!root) throw new Error('the page has no root to render into');

// The board is files, so the frame asks the machine it runs on for nothing.
createRoot(root).render(<Frame brand={brand} host={offTheShelf} />);
