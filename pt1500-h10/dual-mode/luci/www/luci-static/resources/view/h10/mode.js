'use strict';
'require view';
'require rpc';
'require ui';

var callStatus = rpc.declare({
	object: 'luci.h10-mode',
	method: 'status'
});

var callSwitch = rpc.declare({
	object: 'luci.h10-mode',
	method: 'switch',
	params: ['mode']
});

var callSavePPPoE = rpc.declare({
	object: 'luci.h10-mode',
	method: 'save_pppoe',
	params: ['username', 'password']
});

return view.extend({
	load: function() {
		return callStatus();
	},

	handleSwitch: function(target) {
		var label = target === 'router'
			? '应急主路由模式 (Router · 192.168.100.1 / .20)'
			: '日常纯桥接模式 (Bridge · 192.168.1.1)';
		var tip = target === 'router'
			? '切入应急主路由后：H10 将通过 pon0 自行 PPPoE 拨号，开启 DHCP 与防火墙，并接管 192.168.100.1 与 192.168.100.20。请确保已将 2.5G 网线改插到家庭内网交换机！'
			: '切回日常纯桥接后：H10 将停止 PPPoE 与 DHCP，恢复 pon0 <-> lan1 (2.5G) 透明直通给后端主路由拨号，管理 IP 回到 192.168.1.1（lan2~4 本地备用管理 192.168.2.1）。';

		ui.showModal('确认切换运行模式', [
			E('p', {}, [ '确定要切换到 ', E('strong', {}, label), ' 吗？' ]),
			E('p', { 'style': 'color:#c0392b;' }, tip),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'btn', 'click': ui.hideModal }, '取消'),
				' ',
				E('button', {
					'class': 'btn cbi-button-action important',
					'click': function() {
						ui.hideModal();
						callSwitch(target).then(function(res) {
							if (res && res.ok) {
								ui.addNotification('模式切换已启动', [
									E('p', {}, '正在应用「' + label + '」，网络将在 3~10 秒内重启。'),
									E('p', {}, [
										'切换完成后请访问：',
										E('a', { 'href': res.next_url }, res.next_url)
									])
								], 'info');
							} else {
								ui.addNotification('切换失败', E('p', {}, JSON.stringify(res)), 'danger');
							}
						}).catch(function(err) {
							ui.addNotification('请求异常', E('p', {}, String(err)), 'danger');
						});
					}
				}, '确认切换')
			])
		]);
	},

	render: function(st) {
		var modeText = st.mode === 'bridge' ? '日常纯桥接模式 (Bridge)'
			: (st.mode === 'router' ? '应急主路由模式 (Router)' : '出厂默认模式 (未应用双模式)');

		var userInput = E('input', {
			'type': 'text',
			'class': 'cbi-input-text',
			'placeholder': '请输入宽带账号',
			'value': st.pppoe_user || ''
		});
		var passInput = E('input', {
			'type': 'password',
			'class': 'cbi-input-text',
			'placeholder': st.pppoe_has_pass ? '已保存（留空或重填以修改）' : '请输入宽带密码',
			'value': ''
		});

		var self = this;

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, 'PT1500-H10 双模式一键切换'),
			E('div', { 'class': 'cbi-map-descr' },
				'平时作为 2.5G 透明桥接光猫直连主路由；当主路由/宿主机下线维护时，将 2.5G 网线改插交换机并一键切换为应急主路由（自动接管网关/DNS 与防火墙）。'),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, '当前运行状态'),
				E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td left', 'width': '30%' }, '当前模式'),
						E('td', { 'class': 'td left' }, E('strong', {}, modeText))
					]),
					E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td left' }, '物理链路'),
						E('td', { 'class': 'td left' },
							'PON (pon0): ' + (st.pon0_up ? '已连接' : '未连接') +
							'　|　2.5G 口 (lan1): ' + (st.lan1_up ? '已连接' : '未连接'))
					]),
					E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td left' }, '接口 IP'),
						E('td', { 'class': 'td left' },
							'br-lan: ' + ((st.br_lan_ips || []).join(', ') || '无') +
							'　|　br-wan: ' + ((st.br_wan_ips || []).join(', ') || '无') +
							'　|　pppoe-wan: ' + ((st.pppoe_ips || []).join(', ') || '未拨号'))
					])
				])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, '模式切换'),
				E('div', { 'style': 'display:flex; gap:12px; flex-wrap:wrap; margin:10px 0;' }, [
					E('button', {
						'class': 'btn cbi-button-apply',
						'click': function() { self.handleSwitch('bridge'); }
					}, '切换到日常纯桥接模式 (Bridge)'),
					E('button', {
						'class': 'btn cbi-button-action important',
						'click': function() { self.handleSwitch('router'); }
					}, '切换到应急主路由模式 (Router)')
				])
			]),

			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, '应急主路由 PPPoE 凭据（预存，切回桥接不丢失）'),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, '宽带账号'),
					E('div', { 'class': 'cbi-value-field' }, userInput)
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, '宽带密码'),
					E('div', { 'class': 'cbi-value-field' }, passInput)
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, ''),
					E('div', { 'class': 'cbi-value-field' }, [
						E('button', {
							'class': 'btn cbi-button-save',
							'click': function() {
								var u = userInput.value.trim();
								var p = passInput.value;
								if (!u) {
									ui.addNotification('提示', E('p', {}, '请填写宽带账号'), 'warning');
									return;
								}
								callSavePPPoE(u, p).then(function(r) {
									if (r && r.ok) {
										ui.addNotification('保存成功', E('p', {}, '应急主路由 PPPoE 凭据已保存到模板。'), 'info');
									}
								});
							}
						}, '保存 PPPoE 凭据')
					])
				])
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
