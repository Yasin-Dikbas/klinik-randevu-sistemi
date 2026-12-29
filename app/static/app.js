document.querySelectorAll('[data-autosubmit]').forEach(form =>
  form.addEventListener('change', () => form.reportValidity() && form.submit()));

document.querySelectorAll('[data-confirm]').forEach(form =>
  form.addEventListener('submit', event => confirm(form.dataset.confirm) || event.preventDefault()));

const dialog = document.getElementById('cancel-dialog');
if (dialog) {
  document.querySelectorAll('[data-cancel]').forEach(button => button.addEventListener('click', () => {
    dialog.querySelector('form').action = `/appointments/${button.dataset.cancel}/cancel`;
    const noShow = dialog.querySelector('.no-show');
    noShow.formAction = `/appointments/${button.dataset.cancel}/no-show`;
    noShow.hidden = !('started' in button.dataset);
    document.getElementById('cancel-name').textContent = button.dataset.name;
    document.getElementById('cancel-info').textContent = button.dataset.info;
    dialog.showModal();
  }));
  dialog.querySelector('[data-close]').addEventListener('click', () => dialog.close());
}

document.getElementById('rx-add')?.addEventListener('click', () => {
  const rows = document.getElementById('rx-rows');
  rows.append(document.getElementById('rx-template').content.cloneNode(true));
  rows.lastElementChild.querySelector('select').focus();
});
