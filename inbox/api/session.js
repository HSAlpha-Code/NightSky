import { storage } from '../lib/storage.js';
import { endpoint } from '../lib/inbox.js';

export default { fetch: endpoint('session', storage) };
