cuda_tile.module @m {
  entry @moe_route_nonpow2_e12_k4(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg0 : tile<ptr<f32>>
    %3 = make_tensor_view %2, shape = [17, 12], strides = [12, 1] : tensor_view<17x12xf32, strides=[12, 1]>
    %4 = make_partition_view %3 : partition_view<tile=(1x16), padding_value = neg_inf, tensor_view<17x12xf32, strides=[12, 1]>, dim_map=[0, 1]>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8, %9 = load_view_tko weak %4[%5, %1] token=%0 : partition_view<tile=(1x16), padding_value = neg_inf, tensor_view<17x12xf32, strides=[12, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x16xf32>, token
    %10 = reshape %8 : tile<1x16xf32> -> tile<16xf32>
    %11 = reduce %10 dim=0 identities=[-Infinity : f32] : tile<16xf32> -> tile<f32> (%12: tile<f32>, %13: tile<f32>) {
      %14 = maxf %12, %13 : tile<f32>
      yield %14 : tile<f32>
    }
    %15 = reshape %11 : tile<f32> -> tile<1xf32>
    %16 = broadcast %15 : tile<1xf32> -> tile<16xf32>
    %17 = subf %10, %16 rounding<nearest_even> : tile<16xf32>
    %18 = exp %17 : tile<16xf32>
    %19 = reduce %18 dim=0 identities=[0.0 : f32] : tile<16xf32> -> tile<f32> (%20: tile<f32>, %21: tile<f32>) {
      %22 = addf %20, %21 rounding<nearest_even> : tile<f32>
      yield %22 : tile<f32>
    }
    %23 = reshape %19 : tile<f32> -> tile<1xf32>
    %24 = broadcast %23 : tile<1xf32> -> tile<16xf32>
    %25 = divf %18, %24 rounding<nearest_even> : tile<16xf32>
    %26 = iota : tile<16xi32>
    %27 = constant <i32: 12> : tile<16xi32>
    %28 = cmpi less_than %26, %27, signed : tile<16xi32> -> tile<16xi1>
    %29 = constant <f32: -Infinity> : tile<16xf32>
    %30 = select %28, %25, %29 : tile<16xi1>, tile<16xf32>
    %31 = iota : tile<4xi32>
    %32 = constant <i32: 0> : tile<4xi32>
    %33 = constant <f32: 0.0> : tile<4xf32>
    %34 = reduce %30 dim=0 identities=[-Infinity : f32] : tile<16xf32> -> tile<f32> (%35: tile<f32>, %36: tile<f32>) {
      %37 = maxf %35, %36 : tile<f32>
      yield %37 : tile<f32>
    }
    %38 = reshape %34 : tile<f32> -> tile<1xf32>
    %39 = broadcast %38 : tile<1xf32> -> tile<16xf32>
    %40 = cmpf equal ordered %30, %39 : tile<16xf32> -> tile<16xi1>
    %41 = constant <i32: 12> : tile<16xi32>
    %42 = select %40, %26, %41 : tile<16xi1>, tile<16xi32>
    %43 = reduce %42 dim=0 identities=[2147483647 : i32] : tile<16xi32> -> tile<i32> (%44: tile<i32>, %45: tile<i32>) {
      %46 = mini %44, %45 signed : tile<i32>
      yield %46 : tile<i32>
    }
    %47 = reshape %43 : tile<i32> -> tile<1xi32>
    %48 = broadcast %47 : tile<1xi32> -> tile<16xi32>
    %49 = cmpi equal %26, %48, signed : tile<16xi32> -> tile<16xi1>
    %50 = constant <f32: -Infinity> : tile<16xf32>
    %51 = select %49, %50, %30 : tile<16xi1>, tile<16xf32>
    %52 = constant <i32: 0> : tile<4xi32>
    %53 = cmpi equal %31, %52, signed : tile<4xi32> -> tile<4xi1>
    %54 = reshape %43 : tile<i32> -> tile<1xi32>
    %55 = broadcast %54 : tile<1xi32> -> tile<4xi32>
    %56 = select %53, %55, %32 : tile<4xi1>, tile<4xi32>
    %57 = reshape %34 : tile<f32> -> tile<1xf32>
    %58 = broadcast %57 : tile<1xf32> -> tile<4xf32>
    %59 = select %53, %58, %33 : tile<4xi1>, tile<4xf32>
    %60 = reduce %51 dim=0 identities=[-Infinity : f32] : tile<16xf32> -> tile<f32> (%61: tile<f32>, %62: tile<f32>) {
      %63 = maxf %61, %62 : tile<f32>
      yield %63 : tile<f32>
    }
    %64 = reshape %60 : tile<f32> -> tile<1xf32>
    %65 = broadcast %64 : tile<1xf32> -> tile<16xf32>
    %66 = cmpf equal ordered %51, %65 : tile<16xf32> -> tile<16xi1>
    %67 = constant <i32: 12> : tile<16xi32>
    %68 = select %66, %26, %67 : tile<16xi1>, tile<16xi32>
    %69 = reduce %68 dim=0 identities=[2147483647 : i32] : tile<16xi32> -> tile<i32> (%70: tile<i32>, %71: tile<i32>) {
      %72 = mini %70, %71 signed : tile<i32>
      yield %72 : tile<i32>
    }
    %73 = reshape %69 : tile<i32> -> tile<1xi32>
    %74 = broadcast %73 : tile<1xi32> -> tile<16xi32>
    %75 = cmpi equal %26, %74, signed : tile<16xi32> -> tile<16xi1>
    %76 = constant <f32: -Infinity> : tile<16xf32>
    %77 = select %75, %76, %51 : tile<16xi1>, tile<16xf32>
    %78 = constant <i32: 1> : tile<4xi32>
    %79 = cmpi equal %31, %78, signed : tile<4xi32> -> tile<4xi1>
    %80 = reshape %69 : tile<i32> -> tile<1xi32>
    %81 = broadcast %80 : tile<1xi32> -> tile<4xi32>
    %82 = select %79, %81, %56 : tile<4xi1>, tile<4xi32>
    %83 = reshape %60 : tile<f32> -> tile<1xf32>
    %84 = broadcast %83 : tile<1xf32> -> tile<4xf32>
    %85 = select %79, %84, %59 : tile<4xi1>, tile<4xf32>
    %86 = reduce %77 dim=0 identities=[-Infinity : f32] : tile<16xf32> -> tile<f32> (%87: tile<f32>, %88: tile<f32>) {
      %89 = maxf %87, %88 : tile<f32>
      yield %89 : tile<f32>
    }
    %90 = reshape %86 : tile<f32> -> tile<1xf32>
    %91 = broadcast %90 : tile<1xf32> -> tile<16xf32>
    %92 = cmpf equal ordered %77, %91 : tile<16xf32> -> tile<16xi1>
    %93 = constant <i32: 12> : tile<16xi32>
    %94 = select %92, %26, %93 : tile<16xi1>, tile<16xi32>
    %95 = reduce %94 dim=0 identities=[2147483647 : i32] : tile<16xi32> -> tile<i32> (%96: tile<i32>, %97: tile<i32>) {
      %98 = mini %96, %97 signed : tile<i32>
      yield %98 : tile<i32>
    }
    %99 = reshape %95 : tile<i32> -> tile<1xi32>
    %100 = broadcast %99 : tile<1xi32> -> tile<16xi32>
    %101 = cmpi equal %26, %100, signed : tile<16xi32> -> tile<16xi1>
    %102 = constant <f32: -Infinity> : tile<16xf32>
    %103 = select %101, %102, %77 : tile<16xi1>, tile<16xf32>
    %104 = constant <i32: 2> : tile<4xi32>
    %105 = cmpi equal %31, %104, signed : tile<4xi32> -> tile<4xi1>
    %106 = reshape %95 : tile<i32> -> tile<1xi32>
    %107 = broadcast %106 : tile<1xi32> -> tile<4xi32>
    %108 = select %105, %107, %82 : tile<4xi1>, tile<4xi32>
    %109 = reshape %86 : tile<f32> -> tile<1xf32>
    %110 = broadcast %109 : tile<1xf32> -> tile<4xf32>
    %111 = select %105, %110, %85 : tile<4xi1>, tile<4xf32>
    %112 = reduce %103 dim=0 identities=[-Infinity : f32] : tile<16xf32> -> tile<f32> (%113: tile<f32>, %114: tile<f32>) {
      %115 = maxf %113, %114 : tile<f32>
      yield %115 : tile<f32>
    }
    %116 = reshape %112 : tile<f32> -> tile<1xf32>
    %117 = broadcast %116 : tile<1xf32> -> tile<16xf32>
    %118 = cmpf equal ordered %103, %117 : tile<16xf32> -> tile<16xi1>
    %119 = constant <i32: 12> : tile<16xi32>
    %120 = select %118, %26, %119 : tile<16xi1>, tile<16xi32>
    %121 = reduce %120 dim=0 identities=[2147483647 : i32] : tile<16xi32> -> tile<i32> (%122: tile<i32>, %123: tile<i32>) {
      %124 = mini %122, %123 signed : tile<i32>
      yield %124 : tile<i32>
    }
    %125 = reshape %121 : tile<i32> -> tile<1xi32>
    %126 = broadcast %125 : tile<1xi32> -> tile<16xi32>
    %127 = cmpi equal %26, %126, signed : tile<16xi32> -> tile<16xi1>
    %128 = constant <f32: -Infinity> : tile<16xf32>
    %129 = select %127, %128, %103 : tile<16xi1>, tile<16xf32>
    %130 = constant <i32: 3> : tile<4xi32>
    %131 = cmpi equal %31, %130, signed : tile<4xi32> -> tile<4xi1>
    %132 = reshape %121 : tile<i32> -> tile<1xi32>
    %133 = broadcast %132 : tile<1xi32> -> tile<4xi32>
    %134 = select %131, %133, %108 : tile<4xi1>, tile<4xi32>
    %135 = reshape %112 : tile<f32> -> tile<1xf32>
    %136 = broadcast %135 : tile<1xf32> -> tile<4xf32>
    %137 = select %131, %136, %111 : tile<4xi1>, tile<4xf32>
    %138 = reshape %134 : tile<4xi32> -> tile<1x4xi32>
    %139 = assume div_by<16>, %arg1 : tile<ptr<i32>>
    %140 = make_tensor_view %139, shape = [17, 4], strides = [4, 1] : tensor_view<17x4xi32, strides=[4, 1]>
    %141 = make_partition_view %140 : partition_view<tile=(1x4), padding_value = zero, tensor_view<17x4xi32, strides=[4, 1]>, dim_map=[0, 1]>
    %142, %143, %144 = get_tile_block_id : tile<i32>
    %145 = store_view_tko weak %138, %141[%5, %143] token=%0 : tile<1x4xi32>, partition_view<tile=(1x4), padding_value = zero, tensor_view<17x4xi32, strides=[4, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    %146 = reshape %137 : tile<4xf32> -> tile<1x4xf32>
    %147 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %148 = make_tensor_view %147, shape = [17, 4], strides = [4, 1] : tensor_view<17x4xf32, strides=[4, 1]>
    %149 = make_partition_view %148 : partition_view<tile=(1x4), padding_value = zero, tensor_view<17x4xf32, strides=[4, 1]>, dim_map=[0, 1]>
    %150 = store_view_tko weak %146, %149[%5, %143] token=%145 : tile<1x4xf32>, partition_view<tile=(1x4), padding_value = zero, tensor_view<17x4xf32, strides=[4, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
