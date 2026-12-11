// Only API operations needed by the disposable native acceptance tests are reachable.
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

export function createFixtureRoutes({ assistant, regular, fresh, tightenProject }) {
  if (![assistant, regular, fresh, ...(tightenProject ? [tightenProject] : [])].every(id => uuid.test(id)) ||
      regular === fresh) throw new Error('Invalid fixture IDs');

  const exact = new Map();
  const add = (method, pathname, query = []) => exact.set(method + ' ' + pathname, { pathname, query });
  const roots = ['/api/v1/me/identity', '/api/v1/assistants/' + assistant + '/identity'];
  const [builtIn, named] = roots;
  for (const root of roots) {
    add('GET', root);
    add('PUT', root);
    add('GET', root + '/profile', ['projectId']);
    add('GET', root + '/changes', ['projectId', 'cursor', 'limit']);
    add('GET', root + '/journal', ['projectId', 'query', 'kind', 'status', 'author', 'cursor', 'limit', 'from', 'to']);
    add('DELETE', root + '/journal');
    add('GET', root + '/journal/impact');
    add('POST', root + '/reflect');
  }
  add('GET', '/api/v1/projects');
  if (tightenProject) add('PATCH', '/api/v1/projects/' + tightenProject);

  function entryRoute(method, path) {
    const root = [builtIn, named].find(prefix => path.startsWith(prefix + '/journal/'));
    if (!root) return;
    const [id, action = '', ...extra] = path.slice(root.length + '/journal/'.length).split('/');
    if (!uuid.test(id) || extra.length) return;
    const entry = root + '/journal/' + id;
    if (!action && ['GET', 'PATCH', 'DELETE'].includes(method)) {
      return { pathname: entry, query: method === 'DELETE' ? ['revision'] : [] };
    }
    if (method === 'GET' && ['impact', 'revisions'].includes(action)) return { pathname: entry + '/' + action, query: [] };
    if (method === 'POST' && root === named && action === 'share') return { pathname: entry + '/share', query: [] };
  }

  return {
    apiPath(method, target) {
      const [encodedPath, ...rest] = target.split('?');
      // The Swift SDK encodes hyphens in resource IDs. Match their canonical UUID spelling.
      const path = encodedPath.replace(/%2d/gi, '-');
      const route = exact.get(method + ' ' + path) ?? entryRoute(method, path);
      if (!route) return;
      const query = new URLSearchParams(rest.join('?'));
      if ([...query.keys()].some(key => !route.query.includes(key))) return;
      const encoded = query.toString();
      return route.pathname + (encoded ? '?' + encoded : '');
    },

    voicePath(target) {
      if (target === '/live') return '/live';
      const [path, query] = target.split('?');
      if (path !== '/realtime') return;
      const params = new URLSearchParams(query);
      const conversation = [regular, fresh].find(id => id === params.get('conversationId'));
      if (conversation && params.get('platform') === 'openai') {
        return '/realtime?platform=openai&conversationId=' + conversation;
      }
    }
  };
}
