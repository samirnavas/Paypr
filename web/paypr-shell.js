window.addEventListener('flutter-first-frame', () => {
  document.querySelector('#paypr-launch-status')?.remove();
}, { once: true });

if ('serviceWorker' in navigator && window.isSecureContext) {
  window.addEventListener('load', async () => {
    try {
      const alreadyControlled = navigator.serviceWorker.controller !== null;
      const registration = await navigator.serviceWorker.register(
        '/paypr-service-worker.js', { updateViaCache: 'none' },
      );
      const showUpdate = () => {
        if (alreadyControlled && registration.waiting) {
          document.querySelector('#paypr-update').hidden = false;
        }
      };
      registration.addEventListener('updatefound', () => {
        registration.installing?.addEventListener('statechange', showUpdate);
      });
      showUpdate();
    } catch (error) {
      console.warn('Paypr offline app loading is unavailable.', error);
    }
  }, { once: true });
}
