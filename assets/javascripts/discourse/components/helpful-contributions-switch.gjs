// Forum 2.0: the switch in Settings, Account for Helpful contributions. Off until the member turns it
// on; it joins or leaves the self-join group the leaderboard lists.
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { i18n } from "discourse-i18n";

export default class HelpfulContributionsSwitch extends Component {
  @service currentUser;
  @service siteSettings;

  @tracked on = null;
  groupId = null;
  @tracked busy = false;

  constructor() {
    super(...arguments);
    this.check();
  }

  get show() {
    const user = this.args.outletArgs?.model;
    return (
      this.siteSettings.helpful_contributions_enabled &&
      user &&
      this.currentUser?.id === user.id &&
      !this.currentUser.staff
    );
  }

  get unavailable() {
    return this.busy || this.on === null || !this.groupId;
  }

  async check() {
    if (!this.show) {
      return;
    }
    try {
      const r = await ajax("/helpful-contributions.json", {
        data: { me: "1" },
      });
      this.on = !!r.participating;
      this.groupId = r.group_id;
    } catch {
      // unknown is not the same as off: the switch stays disabled rather than showing a wrong state
      this.on = null;
      this.groupId = null;
    }
  }

  @action
  async toggle(e) {
    const want = e.target.checked;
    if (!this.groupId) {
      e.target.checked = !want;
      return;
    }
    this.busy = true;
    try {
      // core joins and leaves a group by its id (/groups/:id/join); /g/<name>/join.json is a 404
      await ajax(`/groups/${this.groupId}/${want ? "join" : "leave"}.json`, {
        type: want ? "PUT" : "DELETE",
      });
      this.on = want;
    } catch (err) {
      e.target.checked = !want;
      popupAjaxError(err);
    } finally {
      this.busy = false;
    }
  }

  <template>
    {{#if this.show}}
      <div class="control-group mf-hc-pref">
        <label class="control-label">{{i18n
            "js.helpful_contributions.title"
          }}</label>
        <label class="checkbox-label">
          <input
            checked={{this.on}}
            disabled={{this.unavailable}}
            id="mf-hc-switch"
            type="checkbox"
            {{on "change" this.toggle}}
          />
          <span>{{i18n "js.helpful_contributions.switch_label"}}
            <a href="/helpful-contributions">{{i18n
                "js.helpful_contributions.switch_link"
              }}</a></span>
        </label>
        <p class="instructions">{{i18n
            "js.helpful_contributions.switch_hint"
          }}</p>
      </div>
    {{/if}}
  </template>
}
