// Toque em uma notificação: abre a aba indicada, com o app aberto ou fechado.
(function () {
  function open(tab) {
    window.pendingTab = tab;
    if (window.onOpenTab) window.onOpenTab();
  }
  var tab = new URLSearchParams(location.search).get('open');
  if (tab) {
    window.pendingTab = tab;
    history.replaceState(null, '', location.pathname + location.hash);
  }
  if (navigator.serviceWorker) {
    navigator.serviceWorker.addEventListener('message', function (e) {
      if (e.data && typeof e.data.open === 'string') open(e.data.open);
    });
  }
  // Conversa aberta: tira o aviso dela da tela do celular.
  window.closeNotifications = function (tag) {
    if (!navigator.serviceWorker) return;
    navigator.serviceWorker.getRegistration().then(function (reg) {
      return reg && reg.getNotifications ? reg.getNotifications({ tag: tag }) : [];
    }).then(function (list) {
      (list || []).forEach(function (n) { n.close(); });
    }).catch(function () {});
  };
})();
