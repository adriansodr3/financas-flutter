// Gravação e reprodução dos áudios das conversas. Nada é enviado daqui: o app
// recebe o áudio, cifra e só então envia.
(function () {
  var MAX_MS = 5 * 60 * 1000;
  // MP4 primeiro: toca em iPhone e Android.
  var TYPES = ['audio/mp4;codecs=mp4a.40.2', 'audio/mp4', 'audio/webm;codecs=opus', 'audio/webm'];
  var rec = null, player = null, url = null, listener = null;

  function session(type) { // iPhone: som no alto-falante, mesmo no modo silencioso
    try { if (navigator.audioSession) navigator.audioSession.type = type; } catch (e) {}
  }
  function release(r) {
    r.stream.getTracks().forEach(function (t) { t.stop(); });
    clearTimeout(r.timer);
    session('auto');
  }

  window.voiceCanRecord = function () {
    return !!(window.MediaRecorder && navigator.mediaDevices && navigator.mediaDevices.getUserMedia);
  };

  // ended: a gravação parou sozinha (tempo máximo, app em segundo plano, ligação).
  window.voiceStart = function (ok, error, ended) {
    if (rec) return error('busy');
    window.voicePause();
    var mine = rec = { cancelled: false };
    session('play-and-record');
    navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true } })
      .then(function (stream) {
        mine.stream = stream;
        if (mine.cancelled) return release(mine);
        var type = TYPES.filter(function (t) { return MediaRecorder.isTypeSupported(t); })[0];
        var options = { audioBitsPerSecond: 32000 };
        if (type) options.mimeType = type;
        var recorder = mine.recorder = new MediaRecorder(stream, options);
        mine.parts = [];
        recorder.ondataavailable = function (e) { if (e.data && e.data.size) mine.parts.push(e.data); };
        recorder.onstop = function () {
          mine.ms = mine.ms || Math.round(performance.now() - mine.start);
          release(mine);
          if (mine.done) return mine.done();
          mine.stopped = true;
          if (!mine.cancelled) ended();
        };
        recorder.start();
        mine.start = performance.now();
        mine.timer = setTimeout(function () { if (recorder.state !== 'inactive') recorder.stop(); }, MAX_MS);
        ok();
      }).catch(function (e) {
        if (rec === mine) rec = null;
        if (mine.stream) release(mine); else session('auto');
        if (!mine.cancelled) error((e && e.name) || 'Error');
      });
  };

  window.voiceStop = function (ok, error) {
    var mine = rec;
    if (!mine || !mine.recorder) return error('none');
    mine.done = function () {
      rec = null;
      var type = (mine.recorder.mimeType || '').split(';')[0];
      new Blob(mine.parts).arrayBuffer().then(function (buf) {
        ok(new Uint8Array(buf), type, mine.ms);
      }, function () { error('read'); });
    };
    if (mine.stopped) return mine.done();
    mine.ms = Math.round(performance.now() - mine.start);
    mine.recorder.stop();
  };

  window.voiceCancel = function () {
    var mine = rec;
    rec = null;
    if (!mine) return;
    mine.cancelled = true;
    if (mine.recorder && mine.recorder.state !== 'inactive') mine.recorder.stop();
    else if (mine.stream) release(mine);
  };

  document.addEventListener('visibilitychange', function () {
    if (document.hidden && rec && rec.recorder && rec.recorder.state === 'recording') {
      rec.ms = Math.round(performance.now() - rec.start);
      rec.recorder.stop();
    }
  });

  // ── Reprodução ─────────────────────────────────────────────
  var SILENCE = 'data:audio/wav;base64,UklGRiQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YQAAAAA=';
  function audio() {
    if (player) return player;
    player = new Audio();
    player.addEventListener('timeupdate', function () { tell('playing'); });
    player.addEventListener('ended', function () { session('auto'); tell('ended'); });
    player.addEventListener('pause', function () { if (!player.ended) tell('paused'); });
    player.addEventListener('error', function () { if (url) tell('error'); });
    return player;
  }
  function tell(state) {
    if (!listener || !url) return;
    if (state === 'playing' && player.paused) return;
    listener(state, Math.round((player.currentTime || 0) * 1000));
  }

  // No próprio toque: o iPhone só libera o som assim, e o áudio ainda vai
  // ser baixado e decifrado.
  window.voicePrime = function () {
    listener = null;
    var p = audio();
    p.src = SILENCE;
    session('playback');
    var started = p.play();
    if (started) started.catch(function () {});
  };
  window.voicePlay = function (bytes, type, from, on) {
    var p = audio();
    listener = null;
    if (url) URL.revokeObjectURL(url);
    url = URL.createObjectURL(new Blob([bytes], { type: type }));
    p.src = url;
    listener = on;
    if (from > 0) p.addEventListener('loadedmetadata', function () {
      try { p.currentTime = from / 1000; } catch (e) {}
    }, { once: true });
    session('playback');
    var started = p.play();
    if (started) started.catch(function (e) { if (!e || e.name !== 'AbortError') on('error', 0); });
  };
  window.voicePause = function () {
    if (player && !player.paused) player.pause();
  };
})();
