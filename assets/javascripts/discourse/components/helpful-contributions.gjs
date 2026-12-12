// Forum 2.0, Helpful contributions: the opt-in leaderboard as one calm table. Everyone who switched it
// on is listed, also with zero points; the server works out the numbers (HelpfulContributionsController).
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import { popupAjaxError } from "discourse/lib/ajax-error";
import { avatarUrl } from "discourse/lib/avatar-utils";
import { eq } from "discourse/truth-helpers";
import { i18n } from "discourse-i18n";

const LEVEL = ["newcomer", "reader", "member", "regular", "regular"];

export default class HelpfulContributions extends Component {
  @service currentUser;

  @tracked data = null;
  // This month by default; Last N months starts at 3 and can be 1 to 36
  @tracked period = "month";
  @tracked months = 3;
  @tracked busy = false;
  @tracked page = 0;

  constructor() {
    super(...arguments);
    this.load();
  }

  // only the newest request may fill the table: switching periods quickly must not show an older answer
  seq = 0;

  async load() {
    const mine = ++this.seq;
    this.data = null;
    try {
      const data = await ajax("/helpful-contributions.json", {
        data: { period: this.period, months: this.months },
      });
      if (mine === this.seq) {
        this.data = data;
      }
    } catch (e) {
      if (mine === this.seq) {
        popupAjaxError(e);
      }
    }
  }

  // the top 30, ten per page; a member further down sees their own place under the table
  get allRows() {
    return (this.data?.rows || []).map((r) => {
      const change =
        r.previous_points === null ? 0 : r.points - r.previous_points;
      return {
        ...r,
        avatar: avatarUrl(r.avatar_template, "medium"),
        ring: `mf-rk-${Math.min(4, Math.max(0, r.trust_level ?? 0))}`,
        level: i18n(
          `js.helpful_contributions.levels.${LEVEL[Math.min(4, Math.max(0, r.trust_level ?? 0))]}`
        ),
        change: r.new_here
          ? i18n("js.helpful_contributions.new")
          : change > 0
            ? `+${change}`
            : change < 0
              ? `${change}`
              : "",
        changeCls: change > 0 ? "up" : change < 0 ? "down" : "",
        isMe: this.currentUser?.id === r.id,
        detail: i18n(
          r.likes === 1
            ? "js.helpful_contributions.detail_one_like"
            : "js.helpful_contributions.detail",
          { solved: r.solved, recognised: r.recognised, likes: r.likes }
        ),
      };
    });
  }

  get top() {
    return this.allRows.slice(0, 30);
  }

  get pages() {
    return Math.max(1, Math.ceil(this.top.length / 10));
  }

  get rows() {
    return this.top.slice(this.page * 10, this.page * 10 + 10);
  }

  get pageList() {
    return [...Array(this.pages).keys()].map((i) => ({
      i,
      label: i18n("js.helpful_contributions.page", {
        from: i * 10 + 1,
        to: Math.min(this.top.length, i * 10 + 10),
      }),
      on: i === this.page,
    }));
  }

  get myPlace() {
    const me = this.allRows.find((r) => r.isMe);
    return me && !this.top.some((r) => r.id === me.id) ? me : null;
  }

  @action
  goTo(i) {
    this.page = i;
  }

  get periodLabel() {
    if (this.period === "all") {
      return i18n("js.helpful_contributions.period_all");
    }
    if (this.period === "months") {
      return this.months === 1
        ? i18n("js.helpful_contributions.period_last_month")
        : i18n("js.helpful_contributions.period_last_months", {
            count: this.months,
          });
    }
    return i18n("js.helpful_contributions.period_month");
  }

  // all time has nothing before it to compare with
  get compare() {
    return this.period !== "all";
  }

  get monthChoices() {
    return Array.from({ length: 36 }, (_, i) => ({
      n: i + 1,
      on: i + 1 === this.months,
    }));
  }

  @action
  setMonths(e) {
    this.months = parseInt(e.target.value, 10) || 3;
    this.period = "months";
    this.page = 0;
    this.load();
  }

  get canJoin() {
    return this.currentUser && !this.currentUser.staff && this.data?.group_id;
  }

  @action
  setPeriod(p) {
    if (p !== this.period) {
      this.period = p;
      this.page = 0;
      this.load();
    }
  }

  @action
  async toggle() {
    // core joins and leaves a group by its id (/groups/:id/join), not by its name: /g/<name>/join.json is a 404
    const groupId = this.data.group_id;
    this.busy = true;
    try {
      await ajax(
        `/groups/${groupId}/${this.data.participating ? "leave" : "join"}.json`,
        {
          type: this.data.participating ? "DELETE" : "PUT",
        }
      );
      await this.load();
    } catch (e) {
      popupAjaxError(e);
    } finally {
      this.busy = false;
    }
  }

  <template>
    <div class="mf-hc">
      <header class="mf-hc-head">
        <h1>{{i18n "js.helpful_contributions.title"}}</h1>
        <p>{{i18n "js.helpful_contributions.intro" period=this.periodLabel}}</p>
      </header>

      <div class="mf-hc-bar">
        <div
          aria-label={{i18n "js.helpful_contributions.period"}}
          class="mf-hc-switch"
          role="group"
        >
          <button
            aria-pressed={{if (eq this.period "month") "true" "false"}}
            class={{if (eq this.period "month") "on"}}
            type="button"
            {{on "click" (fn this.setPeriod "month")}}
          >{{i18n "js.helpful_contributions.this_month"}}</button>
          <span class="mf-hc-months {{if (eq this.period 'months') 'on'}}">
            <button
              aria-pressed={{if (eq this.period "months") "true" "false"}}
              type="button"
              {{on "click" (fn this.setPeriod "months")}}
            >{{i18n "js.helpful_contributions.last"}}</button>
            <select
              aria-label={{i18n "js.helpful_contributions.number_of_months"}}
              {{on "change" this.setMonths}}
            >
              {{#each this.monthChoices as |m|}}
                <option selected={{m.on}} value={{m.n}}>{{m.n}}</option>
              {{/each}}
            </select>
            <span aria-hidden="true">{{i18n
                "js.helpful_contributions.months"
              }}</span>
          </span>
          <button
            aria-pressed={{if (eq this.period "all") "true" "false"}}
            class={{if (eq this.period "all") "on"}}
            type="button"
            {{on "click" (fn this.setPeriod "all")}}
          >{{i18n "js.helpful_contributions.all_time"}}</button>
        </div>
        {{#if this.canJoin}}
          <button
            class="btn
              {{if this.data.participating 'btn-default' 'btn-primary'}}"
            disabled={{this.busy}}
            type="button"
            {{on "click" this.toggle}}
          >{{if
              this.data.participating
              (i18n "js.helpful_contributions.stop")
              (i18n "js.helpful_contributions.take_part")
            }}</button>
        {{/if}}
      </div>

      {{#if this.data}}
        {{#if this.allRows.length}}
          <div class="mf-hc-scroll">
            <table class="mf-hc-table">
              <thead>
                <tr>
                  <th class="n">#</th>
                  <th class="who">{{i18n
                      "js.helpful_contributions.member"
                    }}</th>
                  <th
                    class="d"
                    title={{i18n "js.helpful_contributions.solved_title"}}
                  >{{i18n "js.helpful_contributions.solved"}}</th>
                  <th
                    class="d"
                    title={{i18n "js.helpful_contributions.recognised_title"}}
                  >{{i18n "js.helpful_contributions.recognised"}}</th>
                  <th
                    class="d"
                    title={{i18n "js.helpful_contributions.likes_title"}}
                  >{{i18n "js.helpful_contributions.likes"}}</th>
                  <th class="pts">{{i18n
                      "js.helpful_contributions.points"
                    }}</th>
                  {{#if this.compare}}<th
                      title={{i18n "js.helpful_contributions.change_title"}}
                    >{{i18n "js.helpful_contributions.change"}}</th>{{/if}}
                </tr>
              </thead>
              <tbody>
                {{#each this.rows as |r|}}
                  <tr class={{if r.isMe "me"}}>
                    <td class="n">{{r.rank}}</td>
                    <td class="who">
                      <a
                        class="mf-hc-user"
                        data-user-card={{r.username}}
                        href="/u/{{r.username}}"
                      >
                        <img
                          alt=""
                          class="avatar {{r.ring}}"
                          height="32"
                          src={{r.avatar}}
                          width="32"
                        />
                        <span><b>{{if r.name r.name r.username}}</b>
                          <small>{{if r.title r.title r.level}}</small>
                          <small
                            class="mf-hc-detail"
                          >{{r.detail}}</small></span>
                      </a>
                    </td>
                    <td class="d">{{r.solved}}</td>
                    <td class="d">{{r.recognised}}</td>
                    <td class="d">{{r.likes}}</td>
                    <td class="pts">{{r.points}}</td>
                    {{#if this.compare}}<td
                        class="chg {{r.changeCls}}"
                      >{{r.change}}</td>{{/if}}
                  </tr>
                {{/each}}
              </tbody>
            </table>
          </div>
          {{#if (eq this.pages 1)}}{{else}}
            <nav
              aria-label={{i18n "js.helpful_contributions.pages"}}
              class="mf-hc-pages"
            >
              {{#each this.pageList as |pg|}}
                <button
                  aria-current={{if pg.on "page"}}
                  class={{if pg.on "on"}}
                  type="button"
                  {{on "click" (fn this.goTo pg.i)}}
                >{{pg.label}}</button>
              {{/each}}
            </nav>
          {{/if}}
          {{#if this.myPlace}}
            <p class="mf-hc-note">{{i18n
                "js.helpful_contributions.my_place"
                rank=this.myPlace.rank
                points=this.myPlace.points
              }}</p>
          {{/if}}
          {{#if (eq this.allRows.length 1)}}
            <p class="mf-hc-note">{{i18n
                "js.helpful_contributions.only_you"
              }}</p>
          {{/if}}
        {{else}}
          <p class="mf-hc-empty">{{i18n "js.helpful_contributions.empty"}}</p>
        {{/if}}
      {{else}}
        <p class="mf-hc-empty">{{i18n "js.helpful_contributions.loading"}}</p>
      {{/if}}
    </div>
  </template>
}
