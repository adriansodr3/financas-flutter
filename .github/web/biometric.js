// Face ID ou digital para abrir o app e as conversas. O aparelho cria uma chave de
// acesso e, após reconhecer a pessoa, devolve um segredo (extensão PRF) que
// abre a chave das conversas guardada só neste aparelho.
(function () {
  function b64(buf) {
    var s = '', a = new Uint8Array(buf);
    for (var i = 0; i < a.length; i++) s += String.fromCharCode(a[i]);
    return btoa(s);
  }
  function bytes(s) {
    return Uint8Array.from(atob(s), function (c) { return c.charCodeAt(0); });
  }
  function random(n) { return crypto.getRandomValues(new Uint8Array(n)); }
  function secret(cred) {
    var ext = cred.getClientExtensionResults ? cred.getClientExtensionResults() : {};
    var first = ext.prf && ext.prf.results && ext.prf.results.first;
    return { enabled: !!(ext.prf && (ext.prf.enabled || first)), value: first ? b64(first) : '' };
  }
  // O iOS aceita um pedido por vez: o novo encerra o que ficou pendente.
  var pending = null;
  function start() {
    if (pending) pending.abort();
    pending = new AbortController();
    return pending.signal;
  }
  function fail(error) {
    return function (e) { error((e && e.name) || 'Error'); };
  }

  window.bioAvailable = function (done) {
    if (!window.PublicKeyCredential || !navigator.credentials ||
        !PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable) return done(false);
    PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable()
      .then(function (ok) { done(!!ok); }, function () { done(false); });
  };

  window.bioCreate = function (name, salt, ok, error) {
    if (!window.PublicKeyCredential || !navigator.credentials) return error('unsupported');
    navigator.credentials.create({ signal: start(), publicKey: {
      challenge: random(32),
      rp: { id: location.hostname, name: 'Finanças Pessoais' },
      user: { id: random(16), name: name, displayName: 'Finanças Pessoais' },
      pubKeyCredParams: [{ type: 'public-key', alg: -7 }, { type: 'public-key', alg: -257 }],
      authenticatorSelection: {
        authenticatorAttachment: 'platform', residentKey: 'preferred', userVerification: 'required'
      },
      timeout: 60000,
      extensions: { prf: { eval: { first: bytes(salt) } } }
    } }).then(function (cred) {
      var s = secret(cred);
      if (!s.enabled) return error('unsupported');
      ok(b64(cred.rawId), s.value); // vazio: o segredo só vem no próximo reconhecimento
    }).catch(fail(error));
  };

  window.bioUnlock = function (id, salt, ok, error) {
    if (!window.PublicKeyCredential || !navigator.credentials) return error('unsupported');
    navigator.credentials.get({ signal: start(), publicKey: {
      challenge: random(32),
      rpId: location.hostname,
      allowCredentials: [{ type: 'public-key', id: bytes(id), transports: ['internal'] }],
      userVerification: 'required',
      timeout: 60000,
      extensions: { prf: { eval: { first: bytes(salt) } } }
    } }).then(function (cred) {
      var s = secret(cred);
      if (!s.value) return error('unsupported');
      ok(id, s.value);
    }).catch(fail(error));
  };
})();
