import VetterAreaSettings from "../../../../admin/components/vetter-area-settings";

export default <template>
  <VetterAreaSettings
    @area="vetter_blocklists"
    @path="/admin/plugins/discourse-vetter/ip-lists"
  />
</template>
