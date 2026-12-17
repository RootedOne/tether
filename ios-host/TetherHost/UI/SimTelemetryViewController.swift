import UIKit

/// Live SIM & Cellular telemetry, editable SIM 1/2 carrier overrides (iOS 16.4+ `"--"` fallback),
/// and `x.tether.lan/1` fast local transfer control (iOS 12–27, LTR + Persian RTL).
public final class SimTelemetryViewController: UIViewController {
    private let hub: HostHub
    private let tableView: UITableView

    private var sims: [HostSimInfo] = []
    private var battery: (level: Int, charging: Bool) = (100, false)
    private var netFlags: (wifi: Bool, hotspot: Bool, vpn: Bool) = (false, false, false)

    private let sim1Field = UITextField()
    private let sim2Field = UITextField()

    public init(hub: HostHub) {
        self.hub = hub
        self.tableView = UITableView(frame: .zero, style: HostTheme.tableViewStyle)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = HostTheme.localized("tab.sim")
        view.backgroundColor = HostTheme.background

        tableView.backgroundColor = HostTheme.background
        tableView.dataSource = self
        tableView.delegate = self
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: guide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])

        configureTextField(sim1Field, slot: 0)
        configureTextField(sim2Field, slot: 1)
        reloadTelemetry()
    }

    private func configureTextField(_ field: UITextField, slot: Int) {
        field.textColor = HostTheme.label
        field.font = UIFont.systemFont(ofSize: 15)
        field.placeholder = HostTheme.localized("sim.carrier.placeholder")
        field.attributedPlaceholder = NSAttributedString(
            string: HostTheme.localized("sim.carrier.placeholder"),
            attributes: [.foregroundColor: HostTheme.secondaryLabel]
        )
        field.text = hub.store.simProfiles()[slot]?.carrier
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
    }

    private func reloadTelemetry() {
        sims = hub.simEnumerator.currentSims()
        battery = hub.simEnumerator.currentBattery()
        netFlags = hub.simEnumerator.currentNetworkFlags()
        tableView.reloadData()
    }

    @objc private func saveCarrierLabels() {
        view.endEditing(true)
        if let c1 = sim1Field.text?.trimmingCharacters(in: .whitespacesAndNewlines), !c1.isEmpty {
            let p = SimEnumerator.UserSimProfile(slot: 0, carrier: c1)
            hub.store.setSimProfile(p)
            hub.simEnumerator.profiles[0] = p
        }
        if let c2 = sim2Field.text?.trimmingCharacters(in: .whitespacesAndNewlines), !c2.isEmpty {
            let p = SimEnumerator.UserSimProfile(slot: 1, carrier: c2)
            hub.store.setSimProfile(p)
            hub.simEnumerator.profiles[1] = p
        }
        reloadTelemetry()
    }

    @objc private func pushTelemetry() {
        hub.pushTelemetryNow(urgent: true)
        reloadTelemetry()
    }

    @objc private func openLanOffer() {
        _ = hub.lanServer.openOffer()
        reloadTelemetry()
    }
}

extension SimTelemetryViewController: UITableViewDataSource, UITableViewDelegate {
    public func numberOfSections(in tableView: UITableView) -> Int { 4 }

    public func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return HostTheme.localized("sim.section.radios")
        case 1: return HostTheme.localized("sim.section.device")
        case 2: return HostTheme.localized("sim.section.lan")
        default: return HostTheme.localized("sim.section.profiles")
        }
    }

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return max(1, sims.count)
        case 1: return 4
        case 2: return 2
        default: return 3
        }
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = HostTheme.secondaryBackground
        cell.textLabel?.textColor = HostTheme.label
        cell.detailTextLabel?.textColor = HostTheme.secondaryLabel
        cell.selectionStyle = .none

        switch indexPath.section {
        case 0:
            if indexPath.row < sims.count {
                let s = sims[indexPath.row]
                cell.textLabel?.text = String(format: HostTheme.localized("sim.slot"), s.slot + 1) + " · " + s.carrier
                let netText = s.net ?? "--"
                let sigText = HostTheme.ltr("\(netText) · \(s.signal)/4")
                cell.detailTextLabel?.text = sigText
                cell.detailTextLabel?.textColor = (s.service == "in") ? HostTheme.accent : HostTheme.warn
            }
        case 1:
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = HostTheme.localized("sim.battery")
                let pct = HostTheme.ltr("\(battery.level)%")
                let chg = battery.charging ? " ⚡" : ""
                cell.detailTextLabel?.text = pct + chg
                cell.detailTextLabel?.textColor = battery.level <= 15 ? HostTheme.danger : HostTheme.accent
            case 1:
                cell.textLabel?.text = HostTheme.localized("sim.hotspot")
                cell.detailTextLabel?.text = netFlags.hotspot ? HostTheme.localized("common.yes") : HostTheme.localized("common.no")
            case 2:
                cell.textLabel?.text = HostTheme.localized("sim.vpn")
                cell.detailTextLabel?.text = netFlags.vpn ? HostTheme.localized("common.yes") : HostTheme.localized("common.no")
            default:
                cell.textLabel?.text = HostTheme.localized("sim.push")
                cell.textLabel?.textColor = HostTheme.accent
                cell.selectionStyle = .default
            }
        case 2:
            if indexPath.row == 0 {
                let port = hub.lanServer.listeningPort
                cell.textLabel?.text = port > 0
                    ? String(format: HostTheme.localized("sim.lan.listening"), port)
                    : HostTheme.localized("sim.lan.idle")
                cell.textLabel?.textColor = port > 0 ? HostTheme.accent : HostTheme.secondaryLabel
            } else {
                cell.textLabel?.text = HostTheme.localized("sim.lan.open")
                cell.textLabel?.textColor = HostTheme.accent
                cell.selectionStyle = .default
            }
        default:
            if indexPath.row == 0 || indexPath.row == 1 {
                let field = indexPath.row == 0 ? sim1Field : sim2Field
                field.removeFromSuperview()
                field.translatesAutoresizingMaskIntoConstraints = false
                cell.contentView.addSubview(field)
                NSLayoutConstraint.activate([
                    field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
                    field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
                    field.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                    field.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16)
                ])
            } else {
                cell.textLabel?.text = HostTheme.localized("sim.save")
                cell.textLabel?.textColor = HostTheme.accent
                cell.selectionStyle = .default
            }
        }
        return cell
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 && indexPath.row == 3 {
            pushTelemetry()
        } else if indexPath.section == 2 && indexPath.row == 1 {
            openLanOffer()
        } else if indexPath.section == 3 && indexPath.row == 2 {
            saveCarrierLabels()
        }
    }
}
