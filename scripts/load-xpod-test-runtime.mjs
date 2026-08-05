import Module, {createRequire} from 'node:module';

const require = createRequire(import.meta.url);
const supportedXpodVersion = '0.3.68';
const testSecretCellKey = Buffer.alloc(32, 7).toString('base64');

export function filesXpodTestEnvironment(prefix) {
  return {
    XPOD_LOCAL_AUTO_PROVISION: 'false',
    XPOD_GATEWAY_LOCATOR_KEY_ID: `${prefix}-locator`,
    XPOD_GATEWAY_LOCATOR_SECRET: `${prefix}-locator-secret`,
    XPOD_GATEWAY_INTERNAL_CLIENT_ID: `${prefix}-internal-client`,
    XPOD_GATEWAY_INTERNAL_CLIENT_SECRET: `${prefix}-internal-secret`,
    XPOD_SECRET_CELL_KEY_ID: `${prefix}-secret-cell`,
    XPOD_SECRET_CELL_KEY: testSecretCellKey,
    XPOD_SECRET_CELL_PREVIOUS_KEYS: '{}',
  };
}

/**
 * xpod 0.3.68's published tarball references two workspace-only packages that
 * are not present in the public registry. Files integration does not exercise
 * either AI client configuration or OCR extensions, so provide fail-closed
 * test doubles only while the xpod module graph is loading. Refuse to apply the
 * compatibility bridge to any other xpod version so a future package change
 * cannot silently inherit it.
 */
export async function loadXpodTestRuntime(specifier = '@undefineds.co/xpod/runtime') {
  const {version} = require('@undefineds.co/xpod/package.json');
  const missingAiConnection = !canResolve('@undefineds.co/ai-connection/client-config');
  const missingExtensions = !canResolve('@undefineds.co/extensions');
  const resolvedWebSocket = require('ws');
  const incompatibleWebSocket = typeof resolvedWebSocket.WebSocketServer !== 'function';
  if (!missingAiConnection && !missingExtensions && !incompatibleWebSocket) {
    return import(specifier);
  }
  if (version !== supportedXpodVersion) {
    throw new Error(
      `xpod ${version} has missing workspace runtime packages; the Files test bridge only supports ${supportedXpodVersion}.`,
    );
  }

  const originalLoad = Module._load;
  const compatibleWebSocket = incompatibleWebSocket
    ? createRequire(require.resolve('@solid/community-server/package.json'))('ws')
    : resolvedWebSocket;
  Module._load = function loadWithFilesTestBridge(request, parent, isMain) {
    if (missingAiConnection && request === '@undefineds.co/ai-connection/client-config') {
      return unavailableAiConnectionModule();
    }
    if (missingExtensions && request === '@undefineds.co/extensions') {
      return unavailableExtensionsModule();
    }
    if (
      incompatibleWebSocket &&
      request === 'ws' &&
      parent?.filename?.includes('/@undefineds.co/xpod/')
    ) {
      return compatibleWebSocket;
    }
    return originalLoad.call(this, request, parent, isMain);
  };
  try {
    return await import(specifier);
  } finally {
    Module._load = originalLoad;
  }
}

function canResolve(specifier) {
  try {
    require.resolve(specifier);
    return true;
  } catch {
    return false;
  }
}

function unavailableAiConnectionModule() {
  class UnavailableAiClientConfigAdapter {
    constructor() {
      throw new Error(
        'AI client configuration is unavailable in the Files-only xpod integration runtime.',
      );
    }
  }
  return {
    ClaudeCodeConfigAdapter: UnavailableAiClientConfigAdapter,
    CodeBuddyConfigAdapter: UnavailableAiClientConfigAdapter,
    CodexConfigAdapter: UnavailableAiClientConfigAdapter,
    PiConfigAdapter: UnavailableAiClientConfigAdapter,
  };
}

function unavailableExtensionsModule() {
  return {
    createPaddleOcrReader() {
      throw new Error(
        'OCR extensions are unavailable in the Files-only xpod integration runtime.',
      );
    },
  };
}
